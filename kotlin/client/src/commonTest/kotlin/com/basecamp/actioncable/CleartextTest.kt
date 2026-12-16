package com.basecamp.actioncable

import com.basecamp.actioncable.testing.FakeTransport
import com.basecamp.actioncable.testing.WAIT
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeout
import kotlin.test.Test
import kotlin.test.assertContains
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertTrue
import kotlin.time.Duration.Companion.hours
import kotlin.time.Duration.Companion.milliseconds

private const val SECRET_URL = "wss://user:SECRET-PASSWORD@cable.example.com/cable?token=SECRET-TOKEN#SECRET-FRAGMENT"

class CleartextTest {
    @Test
    fun `refuses credentials over cleartext`() = cableTest {
        val refused =
            listOf(
                "ws://cable.example.com/cable",
                "http://cable.example.com/cable",
                "WS://cable.example.com/cable",
                "ws://localhost.evil.com/cable",
                "ws://localhost@evil.com/cable",
                "ws://127.0.0.1.evil.com/cable",
                "ws://localhost./cable",
                "ws://[::1].evil.com/cable",
                "ws://[2001:db8::1%25eth0.localhost]:3000/cable",
                "ws://evil.com%2F.localhost/cable",
                "ws://localhost.evil.com:3000/cable?host=localhost",
                "ws://localhost:bad port/cable",
                // A WHATWG parser reads evil.com here, a last-@ splitter localhost.
                "ws://evil.com\\@localhost/cable",
                "ws://localhost\\@evil.com/cable",
            )

        refused.forEach { url ->
            val transport = FakeTransport()
            val client = client(transport, url = url, cookie = "session=secret")

            expectRefused(client, transport, url)
        }
    }

    @Test
    fun `sends credentials over cleartext to loopback`() = cableTest {
        val allowed =
            listOf(
                "ws://localhost/cable",
                "ws://localhost:3000/cable",
                "ws://LOCALHOST:3000/cable",
                "http://localhost:3000/cable",
                "ws://127.0.0.1:3000/cable",
                "ws://[::1]:3000/cable",
                "ws://app.localhost/cable",
                "ws://user@localhost/cable",
                "wss://cable.example.com/cable",
                "https://cable.example.com/cable",
            )

        allowed.forEach { url ->
            val transport = FakeTransport()
            val client = client(transport, url = url, cookie = "session=secret")

            welcomed(client, transport)

            assertEquals("session=secret", transport.dialedWith.headers["Cookie"], url)
        }
    }

    @Test
    fun `dials cleartext without credentials`() = cableTest {
        val transport = FakeTransport()
        val client =
            client(
                transport,
                url = "ws://cable.example.com/cable",
                headers = Headers.of("Cookie" to "", "X-Trace" to "1"),
            )

        // An empty Cookie is no credential.
        welcomed(client, transport)
    }

    @Test
    fun `refuses every credential header over cleartext`() = cableTest {
        val credentials: Map<String, (FakeTransport) -> ActionCableClient> =
            mapOf(
                "Cookie" to { transport -> client(transport, url = "ws://cable.example.com/cable", cookie = "session=secret") },
                "Authorization" to { transport ->
                    client(transport, url = "ws://cable.example.com/cable", headers = Headers.of("Authorization" to "Bearer secret"))
                },
                "lowercase cookie" to { transport ->
                    client(transport, url = "ws://cable.example.com/cable", headers = Headers.of("cookie" to "session=secret"))
                },
                "lowercase authorization" to { transport ->
                    client(transport, url = "ws://cable.example.com/cable", headers = Headers.of("authorization" to "Bearer secret"))
                },
                "an empty Cookie beside a lowercase cookie" to { transport ->
                    client(
                        transport,
                        url = "ws://cable.example.com/cable",
                        headers = Headers.from(mapOf("Cookie" to listOf(""), "cookie" to listOf("session=secret"))),
                    )
                },
                "from buildHeaders" to { transport ->
                    client(
                        transport,
                        url = "ws://cable.example.com/cable",
                        buildHeaders = { Headers.of("Authorization" to "Bearer secret") },
                    )
                },
            )

        credentials.forEach { (name, build) ->
            val transport = FakeTransport()

            expectRefused(build(transport), transport, name)
        }
    }

    @Test
    fun `sends credentials over cleartext to a development host`() = cableTest {
        val cases =
            mapOf(
                "ws://cable.myapp.test/cable" to true,
                "ws://CABLE.MyApp.Test:3000/cable" to true,
                "http://cable.myapp.test/cable" to true,
                "ws://x.cable.myapp.test/cable" to false,
                "ws://cable.myapp.test.evil.com/cable" to false,
                "ws://cable.myapp.test@evil.test/cable" to false,
                "ws://cable.myapp.test./cable" to false,
                "ws://other.test/cable" to false,
                // U+212A KELVIN SIGN lowercases to k outside ASCII.
                "ws://Kamal.test/cable" to false,
                "ws://%E2%84%AAamal.test/cable" to false,
            )

        cases.forEach { (url, allowed) ->
            val transport = FakeTransport()
            val client =
                client(
                    transport,
                    url = url,
                    cookie = "session=secret",
                    developmentHosts = listOf("cable.myapp.test", "kamal.test"),
                )

            if (allowed) {
                welcomed(client, transport)
                assertEquals("session=secret", transport.dialedWith.headers["Cookie"], url)
            } else {
                expectRefused(client, transport, url)
            }
        }
    }

    /**
     * The URL parser turns the Kelvin sign's host away before the host is ever
     * matched, so the case above would pass without the ASCII fold. This one
     * reaches the match.
     */
    @Test
    fun `development hosts match in ASCII case alone`() {
        val listed = setOf("kamal.test")

        assertTrue(permitsCleartextHost("KAMAL.test", listed))
        assertFalse(permitsCleartextHost("Kamal.test", listed), "U+212A KELVIN SIGN is not k")
        assertEquals("Kamal.test", asciiLowercase("Kamal.test"), "expected the Kelvin sign left alone")
    }

    @Test
    fun `logs the URL without its query or userinfo`() = cableTest {
        val lines = Channel<String>(Channel.UNLIMITED)
        val transport = FakeTransport()
        transport.failNextDial(RuntimeException("connection refused"))
        val client =
            client(
                transport,
                url = SECRET_URL,
                logger = { lines.trySend(it) },
                initialBackoff = 1.milliseconds,
                longestBackoff = 1.milliseconds,
            )

        welcomed(client, transport)

        val logged = generateSequence { lines.tryReceive().getOrNull() }.joinToString("\n")
        assertTrue(logged.isNotEmpty(), "expected the failed dial to be logged")
        assertContains(logged, "wss://cable.example.com/cable")
        assertFalse("SECRET" in logged, "expected no secret in the log, got: $logged")
    }

    /** Go's connect answers with the context's error and names no URL; here the cancellation names it, and must keep it clean. */
    @Test
    fun `a connect cut short names the URL without its query or userinfo`() = cableTest {
        val transport = FakeTransport()
        transport.failNextDial(RuntimeException("connection refused"))
        val client = client(transport, url = SECRET_URL, initialBackoff = 1.hours, longestBackoff = 1.hours)

        val thrown = CompletableDeferred<Throwable>()
        val connecting =
            scope.launch {
                try {
                    client.connect()
                } catch (failure: Throwable) {
                    thrown.complete(failure)
                    throw failure
                }
            }
        delay(50.milliseconds)
        connecting.cancel()

        val message = withTimeout(WAIT) { thrown.await() }.message.orEmpty()
        assertContains(message, "wss://cable.example.com/cable")
        assertFalse("SECRET" in message, "expected no secret in the cancellation, got: $message")
    }

    @Test
    fun `redacted URL keeps the origin and path only`() {
        val cases =
            mapOf(
                "wss://cable.example.com/cable" to "wss://cable.example.com/cable",
                "wss://user:pass@cable.example.com:8443/cable?token=t#fragment" to "wss://cable.example.com:8443/cable",
                "ws://[::1]:3000/cable?token=t" to "ws://[::1]:3000/cable",
                "ws://cable.example.com:bad port/?token=t" to "(unparseable URL)",
            )

        cases.forEach { (url, redacted) -> assertEquals(redacted, redactedUrl(url), url) }
    }
}

/**
 * Connects a client that should refuse to dial, and checks that it stopped
 * with the refusal before the transport heard from it.
 */
private suspend fun expectRefused(client: ActionCableClient, transport: FakeTransport, case: String) {
    assertFailsWith<CleartextCredentialsException>(case) { withTimeout(WAIT) { client.connect() } }
    assertIs<CleartextCredentialsException>(client.error, case)
    assertTrue(transport.dialedWith.headers.isEmpty, "expected no dial: $case")
}
