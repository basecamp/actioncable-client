# actioncable-client

One client for Rails' [Action Cable](https://guides.rubyonrails.org/action_cable_overview.html)
per language Basecamp ships in. Each is a complete, independently buildable
package with a README of its own, and each is the Go client in another
language: the same behavior, in the idiom a reader of that language expects.

A client owns one connection and multiplexes subscriptions over it. It waits
for the welcome, resubscribes after every reconnect, resends subscribes that
were never confirmed, treats a quiet connection as dead, and backs off with
jitter — so a caller subscribes once and keeps getting messages.

Two of its three pieces are pluggable. The **transport** carries bytes and
ships as an RFC 6455 WebSocket written on the platform's own sockets, so no
client here has a runtime dependency for it. The **protocol** speaks one wire
format under one subprotocol name, and `actioncable-v1-json` — Rails' own — is
what you get unless you pass another. Swap either for a fake and the whole
client runs in a test with no network at all.


## The clients

Three of the seven are published, and installing them is one line:

| Language                        | Package                                        | Install                                                        |
|---------------------------------|------------------------------------------------|----------------------------------------------------------------|
| [Go](go/README.md)              | `github.com/basecamp/actioncable-client/go/v2` | `go get github.com/basecamp/actioncable-client/go/v2`          |
| [Rust](rust/README.md)          | crate `actioncable-client` on crates.io, lib `actioncable` | `cargo add actioncable-client`                     |
| [Swift](swift/README.md)        | SwiftPM `ActionCable`, from this repository's tags | `.package(url: "https://github.com/basecamp/actioncable-client", from: "2.0.2")` |

The other four are not on any registry yet, so they install from git, at a
release tag:

| Language                           | Name in this repository                       | Install from git                                     |
|------------------------------------|-----------------------------------------------|------------------------------------------------------|
| [TypeScript](typescript/README.md) | `@37signals/actioncable`                      | build and pack it: [the four commands](typescript/README.md#installation) |
| [Python](python/README.md)         | distribution `actioncable-client`, import `actioncable` | `pip install "actioncable-client @ git+https://github.com/basecamp/actioncable-client@v2.0.2#subdirectory=python"` |
| [Ruby](ruby/README.md)             | gem `actioncable-client`, require `actioncable_client` | `bundle add actioncable-client --git https://github.com/basecamp/actioncable-client --ref v2.0.2` |
| [Kotlin](kotlin/README.md)         | `com.basecamp:actioncable-client`             | publish it to Maven Local: [the commands](kotlin/README.md#installation) |

Don't install those four by name. `pip install actioncable-client` installs an
unrelated project that someone else owns on PyPI, and so does
`pip install actioncable`. RubyGems has no `actioncable-client`, and its
`action_cable_client` is someone else's too. npm has no
`@37signals/actioncable` yet, and Basecamp holds that scope, so installing it
by name fails rather than fetching anyone else's code.

The Ruby names steer clear of Rails' own `ActionCable` constant and
`action_cable` require path on purpose: a gem that defined `ActionCable::Client`
would be reaching into Rails' namespace.

One version number covers all seven, and every
[release](https://github.com/basecamp/actioncable-client/releases) carries the
install line for each with that version filled in: a registry line for the
published three, the from-git line for the rest. The v2.0.2 notes give
registry lines for TypeScript, Python, Ruby and Kotlin that don't work; use the
ones above.


## Working on it

Every language directory carries its own `Makefile` — Kotlin its Gradle tasks —
with the same targets, and the root Makefile runs them:

```bash
make check              # every language
make ruby-check         # just one: go, typescript, python, ruby, kotlin, rust, swift
```

Where to look next:

- [go/README.md](go/README.md) — the Go client is the one the others are
  modeled on; its README is the fullest account of how any of them behaves.
- [CONTRIBUTING.md](CONTRIBUTING.md) — discussions come before issues and pull
  requests.
- [RELEASING.md](RELEASING.md) — one version, one tag, seven registries.
- [AGENTS.md](AGENTS.md) — the short version for an agent arriving here.


## License

Released under the MIT License. See [LICENSE](LICENSE).
