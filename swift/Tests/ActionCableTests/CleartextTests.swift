import ActionCable
import ActionCableTesting
import Foundation
import XCTest

final class CleartextTests: CableTestCase {
    /// Connects a client and reports whether the transport was dialed, playing
    /// the welcome when it was. A client that neither dials nor returns in time
    /// is cancelled, so the test fails rather than hangs.
    private func connectOrRefuse(
        _ client: ActionCableClient,
        _ transport: FakeTransport
    ) async -> (dialed: Bool, error: (any Error)?) {
        let connecting = connecting(client)
        let dialing = Task { () -> Bool in
            if let connection = try? await transport.accept() {
                try? await connection.welcome()
                return true
            } else {
                connecting.cancel()
                return false
            }
        }

        let result = await connecting.result
        dialing.cancel()
        let dialed = await dialing.value

        if case .failure(let error) = result {
            return (dialed, error)
        } else {
            return (dialed, nil)
        }
    }

    private func newCredentialedClient(
        _ transport: FakeTransport,
        url: String,
        _ configure: (inout ActionCableClient.Configuration) -> Void = { _ in }
    ) -> ActionCableClient {
        newClient(transport, url: url) {
            $0.cookie = "session=secret"
            configure(&$0)
        }
    }

    func testClientRefusesCredentialsOverCleartext() async throws {
        let refused = [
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
            #"ws://evil.com\@localhost/cable"#,
            #"ws://localhost\@evil.com/cable"#,
            // Foundation decodes a percent-escape in the host.
            "ws://localhost%2Eevil.com/cable",
        ]

        for url in refused {
            let transport = FakeTransport()
            let client = newCredentialedClient(transport, url: url)

            let (dialed, error) = await connectOrRefuse(client, transport)
            XCTAssertFalse(dialed, "expected no dial to \(url)")
            assertCable(error, .cleartextCredentials, url)
        }
    }

    func testClientSendsCredentialsOverCleartextToLoopback() async throws {
        let allowed = [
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
        ]

        for url in allowed {
            let transport = FakeTransport()
            let client = newCredentialedClient(transport, url: url)

            let (dialed, error) = await connectOrRefuse(client, transport)
            XCTAssertTrue(dialed, "expected a dial to \(url)")
            XCTAssertNil(error, url)
            XCTAssertEqual(transport.dialedWith.headers["Cookie"], "session=secret", url)
        }
    }

    func testClientDialsCleartextWithoutCredentials() async throws {
        let transport = FakeTransport()
        let client = newClient(transport, url: "ws://cable.example.com/cable") {
            $0.headers = ["Cookie": "", "X-Trace": "1"]
        }

        let (dialed, error) = await connectOrRefuse(client, transport)
        XCTAssertTrue(dialed, "expected a dial: an empty Cookie is no credential")
        XCTAssertNil(error)
    }

    func testClientRefusesEveryCredentialHeaderOverCleartext() async throws {
        let configurations: [String: @Sendable (inout ActionCableClient.Configuration) -> Void] = [
            "Cookie": { $0.cookie = "session=secret" },
            "Authorization": { $0.headers = ["Authorization": "Bearer secret"] },
            "lowercase cookie": { $0.headers = ["cookie": "session=secret"] },
            "lowercase authorization": { $0.headers = ["authorization": "Bearer secret"] },
            "from a header provider": { $0.headerProvider = { ["Authorization": "Bearer secret"] } },
        ]

        for (name, configure) in configurations {
            let transport = FakeTransport()
            let client = newClient(transport, url: "ws://cable.example.com/cable", configure)

            let (dialed, error) = await connectOrRefuse(client, transport)
            XCTAssertFalse(dialed, "expected no dial with \(name)")
            assertCable(error, .cleartextCredentials, name)
        }
    }

    func testClientSendsCredentialsOverCleartextToADevelopmentHost() async throws {
        let cases = [
            "ws://cable.myapp.test/cable": true,
            "ws://CABLE.MyApp.Test:3000/cable": true,
            "http://cable.myapp.test/cable": true,
            "ws://x.cable.myapp.test/cable": false,
            "ws://cable.myapp.test.evil.com/cable": false,
            "ws://cable.myapp.test@evil.test/cable": false,
            "ws://cable.myapp.test./cable": false,
            "ws://other.test/cable": false,
            // U+212A KELVIN SIGN lowercases to k outside ASCII, and Foundation
            // maps it to k in the host it hands back.
            "ws://\u{212A}amal.test/cable": false,
            "ws://%E2%84%AAamal.test/cable": false,
        ]

        for (url, allowed) in cases {
            let transport = FakeTransport()
            let client = newCredentialedClient(transport, url: url) {
                $0.developmentHosts = ["cable.myapp.test"]
                $0.developmentHosts.insert("KAMAL.test")
            }

            let (dialed, error) = await connectOrRefuse(client, transport)
            XCTAssertEqual(dialed, allowed, url)
            if allowed {
                XCTAssertNil(error, url)
            } else {
                assertCable(error, .cleartextCredentials, url)
            }
        }
    }

    func testClientLogsTheURLWithoutItsQueryOrUserinfo() async throws {
        let logger = RecordingLogger()
        let transport = FakeTransport()
        transport.failNextDial(TestError(what: "connection refused"))
        let client = newClient(
            transport,
            url: "wss://user:SECRET-PASSWORD@cable.example.com/cable?token=SECRET-TOKEN#SECRET-FRAGMENT"
        ) {
            $0.reconnectImmediately()
            $0.logger = logger
        }

        _ = try await welcomed(client, transport)

        let logged = logger.messages.joined(separator: "\n")
        XCTAssertFalse(logger.messages.isEmpty, "expected the failed dial to be logged")
        XCTAssertTrue(logged.contains("wss://cable.example.com/cable"), logged)
        XCTAssertFalse(logged.contains("SECRET"), logged)
    }

    /// Go tests its redactURL directly. The tests here don't reach the module's
    /// internals, so the same table goes through the line a failed dial logs.
    func testRedactURLKeepsTheOriginAndPathOnly() async throws {
        let cases = [
            "wss://cable.example.com/cable": "wss://cable.example.com/cable",
            "wss://user:pass@cable.example.com:8443/cable?token=t#fragment": "wss://cable.example.com:8443/cable",
            "ws://[::1]:3000/cable?token=t": "ws://[::1]:3000/cable",
            "ws://cable.example.com:bad port/?token=t": "(unparseable URL)",
        ]

        for (url, redacted) in cases {
            let logger = RecordingLogger()
            let transport = FakeTransport()
            transport.failNextDial(TestError(what: "connection refused"))
            let client = newClient(transport, url: url) {
                $0.reconnectImmediately()
                $0.logger = logger
            }

            _ = try await welcomed(client, transport)

            let logged = logger.messages.joined(separator: "\n")
            XCTAssertTrue(logged.contains("connection to \(redacted) ended"), "\(url): \(logged)")
            XCTAssertFalse(logged.contains("token"), "\(url): \(logged)")
        }
    }
}
