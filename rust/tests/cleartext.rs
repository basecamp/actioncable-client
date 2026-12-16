//! A credential stays off cleartext: a `Cookie` or an `Authorization` header goes over
//! `wss://`, or over `ws://` to loopback or a development host, and anywhere else the client
//! stops before it dials. Driven over the in-memory fake, so what is under test is the
//! client's check and not the transport's.

#![cfg(feature = "test-support")]
#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    reason = "a test that can't have what it asked for has nothing left to assert"
)]

mod support;

use actioncable::test_support::FakeTransport;
use actioncable::{Client, ClientBuilder, Error};
use http::{HeaderMap, HeaderValue};
use support::{connect, within};

/// Connects a client and reports whether the transport was dialed, playing the welcome
/// when it was.
async fn connect_or_refuse(
    client: &Client,
    transport: &FakeTransport,
) -> (bool, Result<(), Error>) {
    let connecting = connect(client);
    let dialed = tokio::select! {
        conn = transport.accept() => {
            conn.welcome().await;
            true
        }
        () = client.done() => false,
    };
    (dialed, within(connecting).await.unwrap())
}

fn on_the_fake(url: &str, transport: &FakeTransport) -> ClientBuilder {
    Client::builder(url).transport(transport.clone())
}

#[tokio::test]
async fn the_client_refuses_credentials_over_cleartext() {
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
        // The url crate folds each of these to a loopback name; the host as written is not
        // one.
        "ws://%6cocalhost/cable",
        "ws://\u{FF4C}ocalhost/cable",
        "ws://local\thost/cable",
        "ws://0x7f.1/cable",
        // A WHATWG parser reads the host as evil.com, a last-@ splitter as localhost.
        "ws://evil.com\\@localhost/cable",
        "ws://localhost\\@evil.com/cable",
    ];

    for url in refused {
        let transport = FakeTransport::new();
        let client = on_the_fake(url, &transport)
            .cookie("session=secret")
            .build()
            .unwrap();

        let (dialed, outcome) = connect_or_refuse(&client, &transport).await;

        assert!(!dialed, "expected no dial to {url:?}");
        assert!(
            matches!(outcome, Err(Error::CleartextCredentials)),
            "{url:?}: {outcome:?}"
        );
    }
}

#[tokio::test]
async fn the_client_sends_credentials_over_cleartext_to_loopback() {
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
    ];

    for url in allowed {
        let transport = FakeTransport::new();
        let client = on_the_fake(url, &transport)
            .cookie("session=secret")
            .build()
            .unwrap();

        let (dialed, outcome) = connect_or_refuse(&client, &transport).await;

        assert!(dialed, "expected a dial to {url:?}");
        assert!(outcome.is_ok(), "{url:?}: {outcome:?}");
        assert_eq!(
            "session=secret",
            transport.dialed_with().headers.get("cookie").unwrap(),
            "{url:?}"
        );
        client.close().await;
    }
}

#[tokio::test]
async fn the_client_dials_cleartext_without_credentials() {
    let transport = FakeTransport::new();
    let client = on_the_fake("ws://cable.example.com/cable", &transport)
        .header("Cookie", "")
        .header("X-Trace", "1")
        .build()
        .unwrap();

    let (dialed, outcome) = connect_or_refuse(&client, &transport).await;

    assert!(dialed, "expected a dial: an empty Cookie is no credential");
    assert!(outcome.is_ok(), "{outcome:?}");
}

#[tokio::test]
async fn the_client_refuses_every_credential_header_over_cleartext() {
    let credentials: [(&str, fn(ClientBuilder) -> ClientBuilder); 5] = [
        ("Cookie", |builder| builder.cookie("session=secret")),
        ("Authorization", |builder| {
            builder.header("Authorization", "Bearer secret")
        }),
        ("lowercase cookie", |builder| {
            builder.header("cookie", "session=secret")
        }),
        ("lowercase authorization", |builder| {
            builder.header("authorization", "Bearer secret")
        }),
        ("from a header provider", |builder| {
            builder.header_provider(|| async {
                let mut headers = HeaderMap::new();
                headers.insert("authorization", HeaderValue::from_static("Bearer secret"));
                Ok(headers)
            })
        }),
    ];

    for (name, credential) in credentials {
        let transport = FakeTransport::new();
        let client = credential(on_the_fake("ws://cable.example.com/cable", &transport))
            .build()
            .unwrap();

        let (dialed, outcome) = connect_or_refuse(&client, &transport).await;

        assert!(!dialed, "{name}: expected no dial");
        assert!(
            matches!(outcome, Err(Error::CleartextCredentials)),
            "{name}: {outcome:?}"
        );
    }
}

#[tokio::test]
async fn the_client_sends_credentials_over_cleartext_to_a_development_host() {
    let cases = [
        ("ws://cable.myapp.test/cable", true),
        ("ws://CABLE.MyApp.Test:3000/cable", true),
        ("http://cable.myapp.test/cable", true),
        ("ws://x.cable.myapp.test/cable", false),
        ("ws://cable.myapp.test.evil.com/cable", false),
        ("ws://cable.myapp.test@evil.test/cable", false),
        ("ws://cable.myapp.test./cable", false),
        ("ws://other.test/cable", false),
        // U+212A KELVIN SIGN lowercases to k outside ASCII, and IDNA maps it to k: as
        // written, and percent-encoded.
        ("ws://\u{212A}amal.test/cable", false),
        ("ws://%E2%84%AAamal.test/cable", false),
    ];

    for (url, allowed) in cases {
        let transport = FakeTransport::new();
        let client = on_the_fake(url, &transport)
            .cookie("session=secret")
            .development_hosts(["cable.myapp.test"])
            .development_hosts(vec![String::from("kamal.test")])
            .build()
            .unwrap();

        let (dialed, outcome) = connect_or_refuse(&client, &transport).await;

        assert_eq!(allowed, dialed, "{url:?}");
        if allowed {
            assert!(outcome.is_ok(), "{url:?}: {outcome:?}");
        } else {
            assert!(
                matches!(outcome, Err(Error::CleartextCredentials)),
                "{url:?}: {outcome:?}"
            );
        }
        client.close().await;
    }
}

#[test]
fn the_refusal_names_no_url() {
    assert_eq!(
        "refusing to send credentials over ws:// or http:// to a host that is not loopback or a development host",
        Error::CleartextCredentials.to_string()
    );
}

/// `Debug` is where a client most often lands in a log line, and it names the URL the way
/// the log does.
#[test]
fn a_client_prints_its_url_without_its_query_or_userinfo() {
    let client = Client::builder(
        "wss://user:SECRET-PASSWORD@cable.example.com/cable?token=SECRET-TOKEN#SECRET-FRAGMENT",
    )
    .transport(FakeTransport::new())
    .build()
    .unwrap();

    let printed = format!("{client:?}");

    assert!(
        printed.contains("wss://cable.example.com/cable"),
        "{printed}"
    );
    assert!(!printed.contains("SECRET"), "{printed}");
}
