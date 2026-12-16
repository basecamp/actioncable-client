import { describe, expect, it, onTestFinished } from "vitest";
import { CleartextCredentialsError, Client, type ClientOptions } from "../src/index.js";
import { redactURL } from "../src/cleartext.js";
import { FakeTransport } from "../src/testing/index.js";
import { WAIT, testLogger, within } from "./helpers.js";

function newClient(url: string, transport: FakeTransport, options: ClientOptions): Client {
  const client = new Client(url, { transport, logger: testLogger(), ...options });
  onTestFinished(() => client.close());

  return client;
}

/** Connects a client that should be refused, and checks nothing was dialed. */
async function expectRefused(client: Client, transport: FakeTransport): Promise<void> {
  const refused = within(client.connect(), WAIT, "expected the dial to be refused, not made");
  await expect(refused).rejects.toBeInstanceOf(CleartextCredentialsError);
  expect(client.error, "expected the client to stop").toBeInstanceOf(CleartextCredentialsError);
  await transport.expectNoDial();
}

/** Connects a client that should dial, playing the welcome. */
async function expectDialed(client: Client, transport: FakeTransport): Promise<void> {
  const connecting = client.connect();
  await (await transport.accept()).welcome();
  await connecting;
}

describe("Client over cleartext", () => {
  it.each([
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
    // URL reads host evil.com, where a splitter on the last @ reads localhost.
    "ws://evil.com\\@localhost/cable",
    "ws://localhost\\@evil.com/cable",
  ])("refuses credentials over cleartext to %s", async (url) => {
    const transport = new FakeTransport();
    const client = newClient(url, transport, { cookie: "session=secret" });

    await expectRefused(client, transport);
  });

  it.each([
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
  ])("sends credentials over cleartext to loopback: %s", async (url) => {
    const transport = new FakeTransport();
    const client = newClient(url, transport, { cookie: "session=secret" });

    await expectDialed(client, transport);
    expect(transport.header("Cookie")).toBe("session=secret");
  });

  it("dials cleartext without credentials", async () => {
    const transport = new FakeTransport();
    const client = newClient("ws://cable.example.com/cable", transport, {
      headers: { Cookie: "", "X-Trace": "1" },
    });

    // An empty Cookie is no credential.
    await expectDialed(client, transport);
  });

  it.each<[string, ClientOptions]>([
    ["Cookie", { cookie: "session=secret" }],
    ["Authorization", { headers: { Authorization: "Bearer secret" } }],
    ["lowercase cookie", { headers: [["cookie", "session=secret"]] }],
    ["lowercase authorization", { headers: [["authorization", "Bearer secret"]] }],
    ["from headersFor", { headersFor: () => ({ Authorization: "Bearer secret" }) }],
  ])("refuses every credential header over cleartext: %s", async (_name, options) => {
    const transport = new FakeTransport();
    const client = newClient("ws://cable.example.com/cable", transport, options);

    await expectRefused(client, transport);
  });

  it.each<[string, boolean]>([
    ["ws://cable.myapp.test/cable", true],
    ["ws://CABLE.MyApp.Test:3000/cable", true],
    ["http://cable.myapp.test/cable", true],
    ["ws://x.cable.myapp.test/cable", false],
    ["ws://cable.myapp.test.evil.com/cable", false],
    ["ws://cable.myapp.test@evil.test/cable", false],
    ["ws://cable.myapp.test./cable", false],
    ["ws://other.test/cable", false],
    // U+212A KELVIN SIGN lowercases to k outside ASCII, and URL's IDNA mapping
    // folds it to k as well, percent-encoded or not.
    ["ws://Kamal.test/cable", false],
    ["ws://%E2%84%AAamal.test/cable", false],
  ])("sends credentials over cleartext to a development host: %s", async (url, allowed) => {
    const transport = new FakeTransport();
    const client = newClient(url, transport, {
      cookie: "session=secret",
      developmentHosts: ["cable.myapp.test", "kamal.test"],
    });

    if (allowed) {
      await expectDialed(client, transport);
    } else {
      await expectRefused(client, transport);
    }
  });

  it("takes one development host as a string", async () => {
    const listed = new FakeTransport();
    await expectDialed(
      newClient("ws://cable.myapp.test/cable", listed, {
        cookie: "session=secret",
        developmentHosts: "cable.myapp.test",
      }),
      listed,
    );

    const letter = new FakeTransport();
    await expectRefused(
      newClient("ws://c/cable", letter, {
        cookie: "session=secret",
        developmentHosts: "cable.myapp.test",
      }),
      letter,
    );
  });

  it("logs the URL without its query or userinfo", async () => {
    const lines: string[] = [];
    const transport = new FakeTransport();
    transport.failNextDial(new Error("connection refused"));
    const client = newClient(
      "wss://user:SECRET-PASSWORD@cable.example.com/cable?token=SECRET-TOKEN#SECRET-FRAGMENT",
      transport,
      {
        logger: { log: (line) => void lines.push(line) },
        backoff: { initial: 1, longest: 1 },
      },
    );

    await expectDialed(client, transport);

    expect(lines, "expected the failed dial to be logged").not.toEqual([]);
    const logged = lines.join("\n");
    expect(logged).toContain("wss://cable.example.com/cable");
    expect(logged).not.toContain("SECRET");
  });
});

describe("redactURL", () => {
  it("keeps the origin and path only", () => {
    const cases = {
      "wss://cable.example.com/cable": "wss://cable.example.com/cable",
      "wss://user:pass@cable.example.com:8443/cable?token=t#fragment":
        "wss://cable.example.com:8443/cable",
      "ws://[::1]:3000/cable?token=t": "ws://[::1]:3000/cable",
      "ws://cable.example.com:bad port/?token=t": "(unparseable URL)",
    };

    for (const [url, redacted] of Object.entries(cases)) {
      expect(redactURL(url), url).toBe(redacted);
    }
  });
});
