import { afterEach, beforeEach, describe, expect, jest, spyOn, test } from "bun:test";
import { DaemonConnection } from "../src/daemon-connection.ts";
import { EchoDriver } from "../src/echo-driver.ts";
import { protocolVersion, unsupportedVersionCloseCode } from "../src/generated/host-protocol.ts";
import { Session } from "../src/session.ts";
import { StubDaemon } from "./stub-daemon.ts";

const token = "test-host-token";
const location = { file: "src/session.ts", line: 42 };

let daemon: StubDaemon;
let session: Session;
let connection: DaemonConnection;
let problems: string[];

beforeEach(() => {
  daemon = new StubDaemon();
  problems = [];
  session = new Session("s1", new EchoDriver());
  connection = connect();
});

afterEach(async () => {
  connection.close();
  await connection.ended;
  await daemon.stop();
});

function connect(): DaemonConnection {
  return new DaemonConnection({ daemon: daemon.url, token }, session, {
    report: (problem) => problems.push(problem),
    onResume: () => {},
  });
}

/** Runs a command, so everything the host sent before it has arrived. */
async function flush(): Promise<void> {
  await daemon.run("c1", { type: "startSession" });
}

test("sends diagnostics without a location when it is unknown", async () => {
  await daemon.next();
  connection.sendDiagnostic({ severity: "error", message: "first", location });
  connection.sendDiagnostic({ severity: "warning", message: "second", location: undefined });
  await flush();

  daemon.expectDiagnostics(
    { severity: "error", message: "first", ...location },
    { severity: "warning", message: "second" },
  );
});

test.each([
  ["text that JSON escapes", "\u0001".repeat(100_000), "\u0001".repeat(8192)],
  ["a surrogate pair at the cut", `${"x".repeat(8191)}👋`, `${"x".repeat(8191)}\ufffd`],
  ["a token at the cut", `${"x".repeat(8180)}${token}`, `${"x".repeat(8180)}<token>`],
])("cuts a long diagnostic short and stays connected: %s", async (_, message, received) => {
  await daemon.next();
  connection.sendDiagnostic({ severity: "error", message, location });
  await flush();

  daemon.expectDiagnostics({ severity: "error", message: received, ...location });
  expect(problems).toEqual([]);
});

test("drops a diagnostic once the connection has closed", async () => {
  await daemon.next();
  connection.close();
  connection.sendDiagnostic({ severity: "error", message: "too late", location });
  await connection.ended;

  expect(problems).toEqual([]);
});

test("a session outlives its connection and continues on a new one", async () => {
  await daemon.next();
  await flush();
  connection.close();
  await connection.ended;
  daemon.resumeFrom = 1;
  connection = connect();

  expect(await daemon.next()).toMatchObject({ type: "register", sessionId: "s1" });
  expect(await daemon.run("c2", { type: "sendPrompt", text: "hi" })).toMatchObject([
    { seq: 2, event: { type: "textDelta", text: "hi" } },
    { seq: 3, event: { type: "turnEnd" } },
  ]);
});

test("sends no event on a new connection until the daemon says what it has", async () => {
  await daemon.next();
  await flush();
  connection.close();
  await connection.ended;
  daemon.resumeFrom = undefined;
  connection = connect();
  await daemon.next();

  await session.handle({ type: "command", id: "c2", command: { type: "sendPrompt", text: "hi" } });
  connection.sendDiagnostic({ severity: "error", message: "the next message", location });
  while (daemon.diagnosticCount === 0) await Bun.sleep(1);
  daemon.expectDiagnostics({ severity: "error", message: "the next message", ...location });
  expect(daemon.receivedCount).toBe(0);

  daemon.resume(1);
  expect(await daemon.next()).toMatchObject({ seq: 2, event: { type: "textDelta" } });
  expect(await daemon.next()).toMatchObject({ seq: 3, event: { type: "turnEnd" } });
});

test.each([
  [1000, "closed", []],
  [1001, "lost", ["the connection to the daemon closed with code 1001"]],
  [1009, "lost", ["the connection to the daemon closed with code 1009"]],
  [unsupportedVersionCloseCode, "failed", [`the daemon refused protocol version ${protocolVersion}`]],
])("close code %d means the connection is %s", async (code, outcome, reported) => {
  await daemon.next();
  daemon.close(code);

  expect<string>(await connection.ended).toBe(outcome);
  expect(problems).toEqual(reported);
});

test("discards the events the daemon acknowledges, and keeps the rest", async () => {
  await daemon.next();
  await flush();
  await daemon.run("c2", { type: "sendPrompt", text: "hi" });
  expect(session.unacknowledged.map(({ seq }) => seq)).toEqual([1, 2, 3]);

  daemon.acknowledge(2);
  await daemon.run("c3", { type: "sendPrompt", text: "" });
  expect(session.unacknowledged.map(({ seq }) => seq)).toEqual([3, 4]);
  expect(problems).toEqual([]);
});

describe("heartbeats", () => {
  beforeEach(async () => {
    connection.close();
    await connection.ended;
    jest.useFakeTimers();
    connection = connect();
    await daemon.next();
    while (daemon.receivedCount > 0) await daemon.next();
    await daemon.ping();
  });

  afterEach(() => void jest.useRealTimers());

  test("keep a connection that carries nothing else, and aren't events", async () => {
    for (let count = 1; count <= 40; count += 1) {
      jest.advanceTimersByTime(15_000);
      daemon.heartbeat();
      await daemon.ping();
      expect(daemon.heartbeatCount).toBe(count);
    }

    await flush();
    expect(session.unacknowledged.map(({ seq }) => seq)).toEqual([1]);
    expect(problems).toEqual([]);
  });

  test("any message from the daemon counts as one", async () => {
    jest.advanceTimersByTime(29_000);
    daemon.acknowledge(0);
    await daemon.ping();
    jest.advanceTimersByTime(29_000);
    await flush();

    expect(problems).toEqual([]);
  });

  test("after 30 seconds of silence, the connection is lost without waiting for a close", async () => {
    jest.advanceTimersByTime(29_999);
    await daemon.ping();
    expect(problems).toEqual([]);
    jest.advanceTimersByTime(1);

    // Waiting for a close would need the timers to advance again.
    expect(await connection.ended).toBe("lost");
    expect(problems).toEqual(["heard nothing from the daemon for 30 seconds"]);
  });
});

test("fails instead of sending an event over 64 KB, which would drop every connection", async () => {
  await daemon.next();
  await flush();
  daemon.send("c2", { type: "sendPrompt", text: "é".repeat(1 << 15) });

  expect(await connection.ended).toBe("failed");
  expect(problems).toEqual(["an event is too long for the daemon"]);
  expect(daemon.receivedCount).toBe(0);
});

test("a driver failure is an error event, and the session stays usable", async () => {
  await daemon.next();
  await flush();
  const sendPrompt = spyOn(EchoDriver.prototype, "sendPrompt").mockImplementationOnce(() => {
    throw new Error("the agent stopped");
  });

  expect(await daemon.run("c2", { type: "sendPrompt", text: "hi" })).toMatchObject([
    { event: { type: "error", code: "driverFailed", message: "the agent stopped" } },
  ]);
  sendPrompt.mockRestore();
  expect(await daemon.run("c3", { type: "sendPrompt", text: "hi" })).toMatchObject([
    { event: { type: "textDelta", text: "hi" } },
    { event: { type: "turnEnd" } },
  ]);
});
