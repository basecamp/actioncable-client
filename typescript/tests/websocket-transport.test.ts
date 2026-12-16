import { inspect } from "node:util";
import { runInNewContext } from "node:vm";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import {
  ActionCableError,
  Client,
  CloseError,
  ClosedError,
  HandshakeError,
  SUBPROTOCOL_V1_JSON,
  WebSocketTransport,
  isStatusCloser,
  type Connection,
  type WebSocketLike,
} from "../src/index.js";
import { OPCODE } from "../src/transport/rfc6455/frames.js";
import { LoopbackServer, WAIT } from "./loopback-server.js";
import { ROOM_IDENTIFIER, failure, receive, room, sleep, testLogger, within } from "./helpers.js";

let server: LoopbackServer;
const opened: Connection[] = [];

beforeEach(async () => {
  server = await LoopbackServer.start();
});

afterEach(async () => {
  await Promise.all(opened.splice(0).map((connection) => connection.close()));
  await server.stop();
});

async function dial(subprotocols: string[] = []): Promise<Connection> {
  const connection = await new WebSocketTransport().dial(server.url, { subprotocols });
  opened.push(connection);

  return connection;
}

describe("WebSocketTransport", () => {
  it("negotiates the subprotocol", async () => {
    const connection = await dial([SUBPROTOCOL_V1_JSON]);

    expect(connection.subprotocol).toBe(SUBPROTOCOL_V1_JSON);
    expect((await server.accept()).header("Sec-WebSocket-Protocol")).toContain(SUBPROTOCOL_V1_JSON);
  });

  it("round-trips messages", async () => {
    const connection = await dial([SUBPROTOCOL_V1_JSON]);
    const peer = await server.accept();

    await connection.write(`{"command":"subscribe"}`);
    expect(await peer.read()).toBe(`{"command":"subscribe"}`);

    peer.write(OPCODE.text, `{"type":"welcome"}`);
    expect(await connection.read({ signal: AbortSignal.timeout(WAIT) })).toBe(`{"type":"welcome"}`);
  });

  it("reports a server close", async () => {
    const connection = await dial();

    const payload = Buffer.concat([codeOf(4401), Buffer.from("unauthorized")]);
    const peer = await server.accept();
    peer.write(OPCODE.close, payload);
    // The platform's WebSocket reports the close once the socket goes, not on
    // the frame alone, which is the server's job to finish either way.
    peer.end();

    const closed = await failure<CloseError>(
      connection.read({ signal: AbortSignal.timeout(WAIT) }),
    );

    expect(closed).toBeInstanceOf(CloseError);
    expect(closed.code).toBe(4401);
    expect(closed.reason).toBe("unauthorized");
  });

  it("closes with a status", async () => {
    const connection = await dial();
    const peer = await server.accept();

    expect(isStatusCloser(connection)).toBe(true);
    if (!isStatusCloser(connection)) {
      return;
    }
    await connection.closeWithStatus(4000, "done here");

    const frame = await peer.readFrame();
    expect(frame.opcode).toBe(OPCODE.close);
    expect(frame.payload.readUInt16BE(0)).toBe(4000);
    expect(frame.payload.subarray(2).toString()).toBe("done here");
  });

  it("refuses a non-upgrade response", async () => {
    server.reception = "refuse";

    await expect(new WebSocketTransport().dial(server.url, {})).rejects.toBeInstanceOf(
      HandshakeError,
    );
  });

  it("sends no headers of its own, because a page cannot", async () => {
    await dial();

    // The platform decides what an opening WebSocket request carries. This
    // records what the runtime sends so the README's claim stays true.
    expect((await server.accept()).header("Cookie")).toBe("");
  });

  it("gives up on a server that never answers", async () => {
    server.reception = "silence";

    const error = await failure(
      within(
        new WebSocketTransport(undefined, { handshakeTimeout: 200 }).dial(server.url),
        WAIT,
        "the dial never ended",
      ),
    );

    expect(error.name).toBe("TimeoutError");
    expect(await (await server.accept()).hungUp(), "expected the socket to be closed").toBe(true);
  });

  it("stops dialing when aborted", async () => {
    server.reception = "silence";
    const run = new AbortController();

    const dialing = failure(
      within(
        new WebSocketTransport(undefined, { handshakeTimeout: 60_000 }).dial(server.url, {
          signal: run.signal,
        }),
        WAIT,
        "the dial never ended",
      ),
    );
    const peer = await server.accept();
    run.abort();

    expect((await dialing).name).toBe("AbortError");
    expect(await peer.hungUp(), "expected the socket to be closed").toBe(true);
  });

  it("closes while dialing a server that never answers", async () => {
    server.reception = "silence";
    const client = new Client(server.url, {
      transport: new WebSocketTransport(undefined, { handshakeTimeout: 60_000 }),
      logger: testLogger(),
    });

    const connecting = failure(within(client.connect(), WAIT, "connect never returned"));
    const peer = await server.accept();

    await within(client.close(), WAIT, "close waited for the server to answer");
    expect(await connecting).toBeInstanceOf(ClosedError);
    expect(await peer.hungUp(), "expected the socket to be closed").toBe(true);
  });

  it("opens no socket when already aborted", async () => {
    let built = 0;
    const transport = new WebSocketTransport((url, subprotocols) => {
      built += 1;
      return new WebSocket(url, subprotocols) as unknown as WebSocketLike;
    });

    const error = await failure(
      within(
        transport.dial(server.url, { signal: AbortSignal.abort() }),
        WAIT,
        "the dial never ended",
      ),
    );

    expect(error.name).toBe("AbortError");
    expect(built).toBe(0);
  });

  it("keeps the URL out of a parse failure", async () => {
    const error = await failure(
      new WebSocketTransport().dial(
        "ws://user:SECRET-PASSWORD@cable.example.com:bad port/cable?token=SECRET-TOKEN",
      ),
    );

    expect(error, "expected the URL to be refused").toBeInstanceOf(Error);
    // inspect shows the error the way a logger would: its message, cause and
    // own properties, such as the `input` a URL parse failure keeps.
    expect(inspect(error)).not.toContain("SECRET");
    expect(inspect(error)).not.toContain("cable.example.com");
  });

  it("keeps the URL out of a refusal that quotes it, as a browser's does", async () => {
    const url = "ws://user:SECRET-PASSWORD@cable.example.com/cable?token=SECRET-TOKEN";
    const transport = new WebSocketTransport((refused) => {
      throw new DOMException(`The URL '${refused}' is invalid.`, "SyntaxError");
    });

    const error = await failure(transport.dial(url));

    expect(error).toBeInstanceOf(ActionCableError);
    expect(inspect(error)).not.toContain("SECRET");
    expect(inspect(error)).not.toContain("cable.example.com");
  });

  it("keeps the URL out of a refusal from another realm's WebSocket", async () => {
    const url = "ws://user:SECRET-PASSWORD@cable.example.com/cable?token=SECRET-TOKEN";
    const transport = new WebSocketTransport((refused) => {
      const error: unknown = runInNewContext("new SyntaxError(message)", {
        message: `The URL '${refused}' is invalid.`,
      });
      expect(error).not.toBeInstanceOf(Error);
      throw error;
    });

    const error = await failure(transport.dial(url));

    expect(error).toBeInstanceOf(ActionCableError);
    expect(inspect(error)).not.toContain("SECRET");
    expect(inspect(error)).not.toContain("cable.example.com");
  });

  it("runs the whole cable dance over a real socket", async () => {
    const client = new Client(server.url, {
      transport: new WebSocketTransport(),
      logger: testLogger(),
    });

    const connecting = client.connect();
    const peer = await server.accept();
    peer.write(OPCODE.text, `{"type":"welcome"}`);
    await connecting;

    const subscribing = client.subscribe(room());
    expect(await peer.read()).toBe(
      `{"command":"subscribe","identifier":${JSON.stringify(ROOM_IDENTIFIER)}}`,
    );
    peer.write(
      OPCODE.text,
      `{"type":"confirm_subscription","identifier":${JSON.stringify(ROOM_IDENTIFIER)}}`,
    );

    const subscription = await subscribing;
    const messages = subscription.messages();

    peer.write(
      OPCODE.text,
      `{"identifier":${JSON.stringify(ROOM_IDENTIFIER)},"message":{"body":"Hello!"}}`,
    );
    expect((await receive(messages)).toString()).toBe(`{"body":"Hello!"}`);

    await client.close();
    await sleep(10);
  });
});

function codeOf(code: number): Buffer {
  const payload = Buffer.allocUnsafe(2);
  payload.writeUInt16BE(code);

  return payload;
}
