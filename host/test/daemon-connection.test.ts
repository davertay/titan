import { afterEach, beforeEach, expect, spyOn, test } from "bun:test";
import { join } from "node:path";
import { DaemonConnection } from "../src/daemon-connection.ts";
import { EchoDriver } from "../src/echo-driver.ts";
import { StubDaemon } from "./stub-daemon.ts";

const token = "test-host-token";
const location = { file: "src/session.ts", line: 42 };

let daemon: StubDaemon;
let connection: DaemonConnection;
let problems: string[];

beforeEach(() => {
  daemon = new StubDaemon();
  problems = [];
  connection = new DaemonConnection(
    { daemon: daemon.url, sessionId: "s1", driver: new EchoDriver(), token },
    (problem) => problems.push(problem),
  );
});

afterEach(async () => {
  connection.close();
  await connection.ended;
  await daemon.stop();
});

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

test("aborting fails a connection that is already closing", async () => {
  await daemon.next();
  connection.close();
  connection.abort();

  expect(await connection.ended).toBe("failed");
  expect(problems).toEqual([]);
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

test("a diagnostic before registration reaches only stderr", async () => {
  const early = new StubDaemon();
  const host = Bun.spawn(
    [
      process.execPath,
      join(import.meta.dir, "fixtures/early-diagnostic.ts"),
      ...["--daemon", early.url, "--session", "s1", "--driver", "echo"],
    ],
    { env: { TITAN_HOST_TOKEN: token }, stdout: "ignore", stderr: "pipe" },
  );
  expect(await early.next()).toMatchObject({ type: "register" });
  await early.run("c1", { type: "startSession" });
  early.close(1000);

  expect(await host.exited).toBe(0);
  expect(await host.stderr.text()).toMatch(
    /^harness-host: warning at test\/fixtures\/early-diagnostic\.ts:\d+: too early\n$/,
  );
  await early.stop();
});
