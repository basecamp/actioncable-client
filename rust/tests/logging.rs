//! What the client says through `tracing`. A binary of its own, since the subscriber that
//! records the lines is the process's global one.

#![cfg(feature = "test-support")]
#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    reason = "a test that can't have what it asked for has nothing left to assert"
)]

mod support;

use std::fmt::{Debug, Write as _};
use std::sync::{Arc, Mutex};

use actioncable::Client;
use actioncable::test_support::FakeTransport;
use support::{connect, quick_backoff, within};
use tracing::field::{Field, Visit};
use tracing::span::{Attributes, Id, Record};
use tracing::{Event, Metadata, Subscriber};

/// Keeps every event as one line of `name=value` pairs, its message included.
#[derive(Clone, Default)]
struct Lines(Arc<Mutex<Vec<String>>>);

impl Lines {
    fn joined(&self) -> String {
        self.0.lock().unwrap().join("\n")
    }
}

struct Line(String);

impl Visit for Line {
    fn record_debug(&mut self, field: &Field, value: &dyn Debug) {
        write!(self.0, " {}={value:?}", field.name()).unwrap();
    }

    fn record_str(&mut self, field: &Field, value: &str) {
        write!(self.0, " {}={value}", field.name()).unwrap();
    }
}

impl Subscriber for Lines {
    fn enabled(&self, _metadata: &Metadata<'_>) -> bool {
        true
    }

    fn new_span(&self, _span: &Attributes<'_>) -> Id {
        Id::from_u64(1)
    }

    fn record(&self, _span: &Id, _values: &Record<'_>) {}

    fn record_follows_from(&self, _span: &Id, _follows: &Id) {}

    fn event(&self, event: &Event<'_>) {
        let mut line = Line(String::new());
        event.record(&mut line);
        self.0.lock().unwrap().push(line.0);
    }

    fn enter(&self, _span: &Id) {}

    fn exit(&self, _span: &Id) {}
}

#[tokio::test]
async fn the_client_logs_the_url_without_its_query_or_userinfo() {
    let lines = Lines::default();
    tracing::subscriber::set_global_default(lines.clone()).unwrap();

    let transport = FakeTransport::new();
    transport.fail_next_dial("connection refused");
    let client = quick_backoff(
        Client::builder(
            "wss://user:SECRET-PASSWORD@cable.example.com/cable?token=SECRET-TOKEN#SECRET-FRAGMENT",
        )
        .transport(transport.clone()),
    )
    .build()
    .unwrap();

    let connecting = connect(&client);
    transport.accept().await.welcome().await;
    within(connecting).await.unwrap().unwrap();

    let logged = lines.joined();
    assert!(
        logged.contains("connection ended"),
        "expected the failed dial to be logged: {logged}"
    );
    assert!(logged.contains("wss://cable.example.com/cable"), "{logged}");
    assert!(!logged.contains("SECRET"), "{logged}");
}
