from __future__ import annotations

import asyncio
import contextlib
import logging
from typing import Any

import pytest
from conftest import start

from actioncable import CleartextCredentialsError, Client
from actioncable._cleartext import redact_url
from actioncable.testing import WAIT, FakeTransport

FAST = (0.001, 0.001)


async def connect_or_refuse(url: str, **options: Any) -> tuple[bool, FakeTransport, BaseException | None]:
    """Connect a client and report whether the transport was dialed, playing
    the welcome when it was, and what connect raised."""
    transport = FakeTransport()
    client = Client(url, transport=transport, **options)

    connecting = start(client.connect())
    accepting = start(transport.accept())
    try:
        done, _ = await asyncio.wait([connecting, accepting], timeout=WAIT, return_when=asyncio.FIRST_COMPLETED)
        if not done:
            raise AssertionError("connect neither dialed nor returned")

        dialed = accepting in done
        if dialed:
            await accepting.result().welcome()

        await asyncio.wait([connecting], timeout=WAIT)
        return dialed, transport, connecting.exception()
    finally:
        accepting.cancel()
        with contextlib.suppress(asyncio.CancelledError, AssertionError):
            await accepting
        await client.close()


async def test_client_refuses_credentials_over_cleartext() -> None:
    refused = [
        "ws://cable.example.com/cable",
        "http://cable.example.com/cable",
        "WS://cable.example.com/cable",
        "ws://localhost.evil.com/cable",
        "ws://localhost@evil.com/cable",
        "ws://evil.com\\@localhost/cable",
        "ws://localhost\\@evil.com/cable",
        "ws://127.0.0.1.evil.com/cable",
        "ws://localhost./cable",
        "ws://[::1].evil.com/cable",
        "ws://[2001:db8::1%25eth0.localhost]:3000/cable",
        "ws://evil.com%2F.localhost/cable",
        "ws://localhost.evil.com:3000/cable?host=localhost",
        "ws://localhost:bad port/cable",
    ]

    for url in refused:
        dialed, _, error = await connect_or_refuse(url, cookie="session=secret")

        assert not dialed, f"expected no dial: {url}"
        assert isinstance(error, CleartextCredentialsError), f"{url}: {error!r}"
        assert "evil" not in str(error) and "example" not in str(error), "expected the refusal to name no URL"


async def test_client_sends_credentials_over_cleartext_to_loopback() -> None:
    allowed = [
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

    for url in allowed:
        dialed, transport, error = await connect_or_refuse(url, cookie="session=secret")

        assert dialed, f"expected a dial: {url}"
        assert error is None, f"{url}: {error!r}"
        assert transport.dialed_with.headers["Cookie"] == "session=secret", url


async def test_client_dials_cleartext_without_credentials() -> None:
    dialed, _, error = await connect_or_refuse("ws://cable.example.com/cable", headers={"Cookie": "", "X-Trace": "1"})

    assert dialed, "expected a dial: an empty Cookie is no credential"
    assert error is None


async def test_client_refuses_every_credential_header_over_cleartext() -> None:
    def authorization() -> dict[str, str]:
        return {"Authorization": "Bearer secret"}

    async def authorization_later() -> dict[str, str]:
        return {"authorization": "Bearer secret"}

    options: dict[str, dict[str, Any]] = {
        "Cookie": {"cookie": "session=secret"},
        "Authorization": {"headers": {"Authorization": "Bearer secret"}},
        "lowercase cookie": {"headers": {"cookie": "session=secret"}},
        "lowercase authorization": {"headers": {"authorization": "Bearer secret"}},
        "from headers_func": {"headers_func": authorization},
        "from a coroutine headers_func": {"headers_func": authorization_later},
    }

    for name, option in options.items():
        dialed, _, error = await connect_or_refuse("ws://cable.example.com/cable", **option)

        assert not dialed, f"expected no dial: {name}"
        assert isinstance(error, CleartextCredentialsError), f"{name}: {error!r}"


async def test_client_sends_credentials_over_cleartext_to_a_development_host() -> None:
    cases = {
        "ws://cable.myapp.test/cable": True,
        "ws://CABLE.MyApp.Test:3000/cable": True,
        "http://cable.myapp.test/cable": True,
        "ws://x.cable.myapp.test/cable": False,
        "ws://cable.myapp.test.evil.com/cable": False,
        "ws://cable.myapp.test@evil.test/cable": False,
        "ws://cable.myapp.test./cable": False,
        "ws://other.test/cable": False,
        # U+212A KELVIN SIGN lowercases to k outside ASCII, and urlsplit's
        # hostname lowercases that way.
        "ws://Kamal.test/cable": False,
        "ws://%E2%84%AAamal.test/cable": False,
    }

    for url, allowed in cases.items():
        dialed, _, error = await connect_or_refuse(
            url, cookie="session=secret", development_hosts=["cable.myapp.test", "KAMAL.test"]
        )

        assert dialed == allowed, url
        if allowed:
            assert error is None, f"{url}: {error!r}"
        else:
            assert isinstance(error, CleartextCredentialsError), f"{url}: {error!r}"


async def test_client_takes_one_development_host_as_a_string() -> None:
    dialed, _, _ = await connect_or_refuse(
        "ws://cable.myapp.test/cable", cookie="session=secret", development_hosts="cable.myapp.test"
    )
    assert dialed, "expected a bare string to name one host"

    dialed, _, _ = await connect_or_refuse(
        "ws://c/cable", cookie="session=secret", development_hosts="cable.myapp.test"
    )
    assert not dialed, "expected a bare string not to name each of its letters"


async def test_client_logs_the_url_without_its_query_or_userinfo(caplog: pytest.LogCaptureFixture) -> None:
    caplog.set_level(logging.INFO, logger="actioncable")

    transport = FakeTransport()
    transport.fail_next_dial(ConnectionRefusedError("connection refused"))
    client = Client(
        "wss://user:SECRET-PASSWORD@cable.example.com/cable?token=SECRET-TOKEN#SECRET-FRAGMENT",
        transport=transport,
        backoff=FAST,
    )

    connecting = start(client.connect())
    conn = await transport.accept()
    await conn.welcome()
    await connecting

    # A connection that ends is the other line naming the URL.
    await conn.close()
    await (await transport.accept()).welcome()
    await client.close()

    assert "connecting to" in caplog.text, "expected the failed dial to be logged"
    assert "ended" in caplog.text, "expected the ended connection to be logged"
    assert "wss://cable.example.com/cable" in caplog.text
    assert "SECRET" not in caplog.text


def test_redact_url_keeps_the_origin_and_path_only() -> None:
    cases = {
        "wss://cable.example.com/cable": "wss://cable.example.com/cable",
        "wss://user:pass@cable.example.com:8443/cable?token=t#fragment": "wss://cable.example.com:8443/cable",
        "ws://[::1]:3000/cable?token=t": "ws://[::1]:3000/cable",
        "ws://cable.example.com:bad port/?token=t": "(unparseable URL)",
    }

    for url, redacted in cases.items():
        assert redact_url(url) == redacted, url
