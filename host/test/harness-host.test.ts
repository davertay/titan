import { afterEach, beforeEach, describe, expect, test } from "bun:test";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { type AddressInfo, createServer } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  type HostMessage,
  protocolVersion,
  unsupportedVersionCloseCode,
} from "../src/generated/host-protocol.ts";
import { StubDaemon } from "./stub-daemon.ts";

const executable = join(import.meta.dir, "../dist/harness-host");
const token = "test-host-token";

let daemon: StubDaemon;
let cleanUp: (() => void)[];

beforeEach(() => {
  daemon = new StubDaemon();
  cleanUp = [];
});

afterEach(async () => {
  for (const action of cleanUp) action();
  await daemon.stop();
});

function launch({
  command = [executable],
  url = daemon.url,
  args = ["--daemon", url, "--session", "s1", "--driver", "echo"],
  env = { TITAN_HOST_TOKEN: token },
  cwd,
}: { command?: string[]; url?: string; args?: string[]; env?: Record<string, string>; cwd?: string } = {}) {
  const host = Bun.spawn([...command, ...args], { env, cwd, stdout: "pipe", stderr: "pipe" });
  cleanUp.push(() => host.kill("SIGKILL"));
  return {
    kill: (signal: NodeJS.Signals) => host.kill(signal),
    async exit() {
      const [code, stdout, stderr] = await Promise.all([host.exited, host.stdout.text(), host.stderr.text()]);
      expect(stdout).toBe("");
      expect(stderr).not.toContain(token);
      return { code, stderr };
    },
  };
}

/** Runs a fixture from source, for problems that the compiled host can't be made to have. */
function fixture(name: string): string[] {
  return [process.execPath, join(import.meta.dir, "fixtures", name)];
}

/** Accepts connections but never answers them. */
async function listenSilently() {
  const connected = Promise.withResolvers<void>();
  const open = { count: 0, total: 0 };
  const server = createServer((socket) => {
    open.count += 1;
    open.total += 1;
    socket.on("close", () => (open.count -= 1));
    socket.on("error", () => {});
    connected.resolve();
  });
  cleanUp.push(() => server.close());
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  const { port } = server.address() as AddressInfo;
  return { url: `ws://127.0.0.1:${port}/host`, connected: connected.promise, open };
}

async function launchAndStartSession(driver = "echo") {
  const host = launch({ args: ["--daemon", daemon.url, "--session", "s1", "--driver", driver] });
  await daemon.next();
  await daemon.run("c1", { type: "startSession" });
  return host;
}

function lineOf(code: string, file: string): number {
  const source = readFileSync(join(import.meta.dir, "..", file), "utf8");
  return source.split("\n").findIndex((text) => text.includes(code)) + 1;
}

function deltas(messages: HostMessage[]): string[] {
  return messages.flatMap((message) =>
    message.type === "event" && message.event.type === "textDelta" ? [message.event.text] : [],
  );
}

test("sends the token, then registers first", async () => {
  launch();

  expect(await daemon.next()).toEqual({ type: "register", protocolVersion, sessionId: "s1" });
  expect(daemon.requests).toEqual([{ path: "/host", authorization: `Bearer ${token}` }]);
});

test("starts a session and echoes prompts, numbering events across commands", async () => {
  launch();
  await daemon.next();

  expect(await daemon.run("c1", { type: "startSession" })).toEqual([
    { type: "event", seq: 1, commandId: "c1", event: { type: "sessionStarted" } },
  ]);
  expect(await daemon.run("c2", { type: "sendPrompt", text: "hello big world" })).toEqual([
    { type: "event", seq: 2, commandId: "c2", event: { type: "textDelta", text: "hello " } },
    { type: "event", seq: 3, commandId: "c2", event: { type: "textDelta", text: "big " } },
    { type: "event", seq: 4, commandId: "c2", event: { type: "textDelta", text: "world" } },
    { type: "event", seq: 5, commandId: "c2", event: { type: "turnEnd", reason: "completed" } },
  ]);
  expect(await daemon.run("c3", { type: "sendPrompt", text: "again" })).toEqual([
    { type: "event", seq: 6, commandId: "c3", event: { type: "textDelta", text: "again" } },
    { type: "event", seq: 7, commandId: "c3", event: { type: "turnEnd", reason: "completed" } },
  ]);
});

test("echoes whitespace and Unicode exactly", async () => {
  await launchAndStartSession();
  const text = "  héllo\n\n\t👋🏽  世界 \n";

  expect(deltas(await daemon.run("c2", { type: "sendPrompt", text })).join("")).toBe(text);
});

test("ends the turn straight away for an empty prompt", async () => {
  await launchAndStartSession();

  expect(await daemon.run("c2", { type: "sendPrompt", text: "" })).toEqual([
    { type: "event", seq: 2, commandId: "c2", event: { type: "turnEnd", reason: "completed" } },
  ]);
});

test("ignores an unknown message type, noting only the type", async () => {
  const host = await launchAndStartSession();
  daemon.sendRaw('{"type":"ping","note":"private-content"}');

  expect(await daemon.run("c2", { type: "sendPrompt", text: "hello" })).toEqual([
    { type: "event", seq: 2, commandId: "c2", event: { type: "textDelta", text: "hello" } },
    { type: "event", seq: 3, commandId: "c2", event: { type: "turnEnd", reason: "completed" } },
  ]);
  daemon.close(1000);
  expect(await host.exit()).toEqual({
    code: 0,
    stderr: 'harness-host: ignored a message of unknown type "ping"\n',
  });
});

test("stays usable after refusing commands", async () => {
  launch();
  await daemon.next();

  expect(await daemon.run("c1", { type: "sendPrompt", text: "early" })).toEqual([
    {
      type: "event",
      seq: 1,
      commandId: "c1",
      event: { type: "error", code: "invalidCommand", message: "the session hasn't started" },
    },
  ]);
  expect(await daemon.run("c2", { type: "unknown", raw: { type: "steer" } })).toEqual([
    {
      type: "event",
      seq: 2,
      commandId: "c2",
      event: { type: "error", code: "unsupportedCommand", message: 'unknown command type "steer"' },
    },
  ]);
  expect(await daemon.run("c3", { type: "startSession" })).toEqual([
    { type: "event", seq: 3, commandId: "c3", event: { type: "sessionStarted" } },
  ]);
});

test("reports a diagnostic on stderr and to the daemon with its source location, and completes the turn", async () => {
  const line = lineOf("reportIssue(", "src/faulty-driver.ts");
  const host = await launchAndStartSession("faulty");

  expect(await daemon.run("c2", { type: "sendPrompt", text: "private-content" })).toEqual([
    { type: "event", seq: 2, commandId: "c2", event: { type: "turnEnd", reason: "completed" } },
  ]);
  daemon.expectDiagnostics({
    severity: "error",
    message: "the faulty driver got a prompt",
    file: "src/faulty-driver.ts",
    line,
  });
  daemon.close(1000);
  expect(await host.exit()).toEqual({
    code: 0,
    stderr: `harness-host: error at src/faulty-driver.ts:${line}: the faulty driver got a prompt\n`,
  });
});

test("a diagnostic before registration reaches only stderr", async () => {
  const file = "test/fixtures/early-diagnostic.ts";
  const line = lineOf("reportIssue(", file);
  const host = launch({ command: fixture("early-diagnostic.ts") });
  expect(await daemon.next()).toMatchObject({ type: "register" });
  await daemon.run("c1", { type: "startSession" });
  daemon.expectDiagnostics();
  daemon.close(1000);

  expect(await host.exit()).toEqual({
    code: 0,
    stderr: `harness-host: warning at ${file}:${line}: too early\n`,
  });
});

test("an unexpected diagnostic makes the stub daemon fail the test", async () => {
  await launchAndStartSession("faulty");
  await daemon.run("c2", { type: "sendPrompt", text: "hi" });

  await expect(daemon.stop()).rejects.toThrow("Unexpected diagnostics:");
});

describe("crashing", () => {
  test.each([
    ["an uncaught exception", "throw", "TypeError"],
    ["an unhandled rejection", "reject", "RangeError"],
  ])("reports %s without its message, then exits with code 1", async (_, word, type) => {
    const file = "src/faulty-driver.ts";
    const line = lineOf(`new ${type}(`, file);
    const host = await launchAndStartSession("faulty");
    const text = `${word} private-content\n    at private-content (/src/private-content.ts:1:1)`;
    daemon.send("c2", { type: "sendPrompt", text });

    expect(await host.exit()).toEqual({
      code: 1,
      stderr: `harness-host: error at ${file}:${line}: Uncaught ${type}\n`,
    });
    daemon.expectDiagnostics({ severity: "error", message: `Uncaught ${type}`, file, line });
    expect(daemon.closeCodes).toEqual([1001]);
  });

  test("does the same for an unexpected error while handling a command", async () => {
    const file = "test/fixtures/failing-command.ts";
    const line = lineOf("new TypeError(", file);
    const host = launch({ command: fixture("failing-command.ts") });
    await daemon.next();
    daemon.send("c1", { type: "sendPrompt", text: "private-content" });

    expect(await host.exit()).toEqual({
      code: 1,
      stderr: `harness-host: error at ${file}:${line}: Uncaught TypeError\n`,
    });
    daemon.expectDiagnostics({ severity: "error", message: "Uncaught TypeError", file, line });
  });

  test("reaches stderr before the host has connected", async () => {
    const { url, connected } = await listenSilently();
    const host = launch({ command: fixture("crash-on-signal.ts"), url });
    await connected;
    host.kill("SIGUSR2");

    const { code, stderr } = await host.exit();
    expect(code).toBe(1);
    expect(stderr).toMatch(
      /^harness-host: error at test\/fixtures\/crash-on-signal\.ts:\d+: Uncaught TypeError\n$/,
    );
  });
});

describe("connecting", () => {
  test("redials while nothing is listening, reporting it once", async () => {
    const { url } = daemon;
    await daemon.stop();
    const host = launch({ url });
    await Bun.sleep(1_000);
    host.kill("SIGTERM");

    const { code, stderr } = await host.exit();
    expect(code).toBe(0);
    expect(stderr).toMatch(/^harness-host: can't reach the daemon: .*ECONNREFUSED.*\n$/);
  });

  test("redials when the daemon never answers, dropping the old attempt", async () => {
    const { url, connected, open } = await listenSilently();
    const host = launch({ url });
    await connected;
    const start = performance.now();
    while (open.count === 1) await Bun.sleep(10);
    expect(performance.now() - start).toBeGreaterThan(9_900);
    while (open.total < 2) await Bun.sleep(10);
    host.kill("SIGTERM");

    expect(await host.exit()).toEqual({
      code: 0,
      stderr: "harness-host: can't reach the daemon: no answer within 10 seconds\n",
    });
  }, 15_000);

  test("fails when the daemon refuses the token", async () => {
    daemon.refuseWith = 401;

    expect(await launch().exit()).toEqual({
      code: 1,
      stderr: "harness-host: the daemon refused the token (HTTP status 401)\n",
    });
    expect(daemon.requests.length).toBe(1);
  });

  test.each([404, 500])("redials when the daemon answers with HTTP status %d", async (status) => {
    daemon.refuseWith = status;
    const host = launch();
    while (daemon.requests.length < 2) await Bun.sleep(5);
    daemon.refuseWith = undefined;
    expect(await daemon.next()).toMatchObject({ type: "register" });
    daemon.close(1000);

    expect(await host.exit()).toEqual({
      code: 0,
      stderr: `harness-host: the daemon answered with unexpected HTTP status ${status}\n`,
    });
  });
});

describe("closing", () => {
  test("exits with code 0 when the daemon closes normally", async () => {
    const host = await launchAndStartSession();
    daemon.close(1000);

    expect(await host.exit()).toEqual({ code: 0, stderr: "" });
    expect(daemon.requests.length).toBe(1);
  });

  test("shows the daemon's reason for refusing the protocol version, on one line", async () => {
    const host = launch();
    await daemon.next();
    daemon.close(unsupportedVersionCloseCode, "this daemon\nneeds version 2");

    expect(await host.exit()).toEqual({
      code: 1,
      stderr: `harness-host: the daemon refused protocol version ${protocolVersion}: this daemon needs version 2\n`,
    });
  });

  test.each([
    ["drops", 1006, () => daemon.drop()],
    ["closes as going away", 1001, () => daemon.close(1001)],
  ])("carries on with the turn when the connection %s, and resends what was missed", async (_, code, end) => {
    const host = await launchAndStartSession();
    const words = Array.from({ length: 30 }, (_, index) => `word${index} `);
    daemon.send("c2", { type: "sendPrompt", text: words.join("") });
    for (let seq = 2; seq <= 5; seq += 1) expect(await daemon.next()).toMatchObject({ seq });
    daemon.resumeFrom = 3;
    end();

    const messages: HostMessage[] = [];
    while (messages.at(-1)?.type !== "register") messages.push(await daemon.next());
    messages.length = 0;
    for (;;) {
      const message = await daemon.next();
      messages.push(message);
      if (message.type === "event" && message.event.type === "turnEnd") break;
    }
    expect(messages.map((message) => message.type === "event" && message.seq)).toEqual(
      Array.from({ length: words.length - 1 }, (_, index) => index + 4),
    );
    expect(deltas(messages)).toEqual(words.slice(2));

    daemon.close(1000);
    const { code: exitCode, stderr } = await host.exit();
    expect(exitCode).toBe(0);
    expect(stderr).toMatch(
      new RegExp(`^harness-host: the connection to the daemon closed with code ${code}.*\\n$`),
    );
  });

  test("keeps redialling after its stderr has closed", async () => {
    const script = `exec "$0" "$@" 2> >(head -n 1 > /dev/null)`;
    const host = launch({ command: ["/bin/bash", "-c", script, executable] });
    await daemon.next();
    for (let attempt = 0; attempt < 3; attempt += 1) {
      daemon.drop();
      expect(await daemon.next()).toMatchObject({ type: "register" });
    }
    daemon.close(1000);

    expect(await host.exit()).toEqual({ code: 0, stderr: "" });
  });
});

test.each<[string, string | Uint8Array, string]>([
  ["invalid JSON", "private-content", "invalid JSON"],
  ["a missing field", '{"type":"command","id":"private-content"}', "command: missing"],
  [
    "a mistyped nested field",
    '{"type":"command","id":"c1","command":{"type":"sendPrompt","text":["private-content"]}}',
    "command.text: expected a string, got array",
  ],
  ["a message that isn't an object", '"private-content"', "expected an object, got string"],
  [
    "a binary frame",
    new TextEncoder().encode('{"type":"command","id":"c1","command":{"type":"startSession"}}'),
    "expected a text frame, got a binary frame",
  ],
])("closes the connection and fails on %s", async (_, frame, problem) => {
  const host = await launchAndStartSession();
  daemon.sendRaw(frame);

  expect(await host.exit()).toEqual({
    code: 1,
    stderr: `harness-host: the daemon sent a malformed message: ${problem}\n`,
  });
  expect(daemon.closeCodes).toEqual([1007]);
});

describe.each(["SIGTERM", "SIGINT"] as const)("on %s", (signal) => {
  test("closes the connection and exits with code 0", async () => {
    const host = await launchAndStartSession();
    host.kill(signal);

    expect(await host.exit()).toEqual({ code: 0, stderr: "" });
    expect(daemon.closeCodes).toEqual([1001]);
  });

  test("drops a turn in progress", async () => {
    const host = await launchAndStartSession();
    daemon.send("c2", { type: "sendPrompt", text: "word ".repeat(1_000) });
    await daemon.next();
    host.kill(signal);

    expect(await host.exit()).toEqual({ code: 0, stderr: "" });
    expect(daemon.closeCodes).toEqual([1001]);
  });

  test("exits promptly with code 0 while waiting to redial", async () => {
    const host = await launchAndStartSession();
    await daemon.stop();
    // Long enough for the next wait to be over 1.5 seconds.
    await Bun.sleep(1_700);
    const start = performance.now();
    host.kill(signal);

    expect((await host.exit()).code).toBe(0);
    expect(performance.now() - start).toBeLessThan(1_000);
  });

  test("exits with code 0 while still connecting", async () => {
    const { url, connected } = await listenSilently();
    const host = launch({ url });
    await connected;
    host.kill(signal);

    expect(await host.exit()).toEqual({ code: 0, stderr: "" });
  });
});

describe("launch settings", () => {
  test.each<[string, string[], string]>([
    ["a missing setting", ["--session", "s1", "--driver", "echo"], "--daemon is required"],
    ["an unknown option", ["--other"], "Unknown option '--other'"],
    ["an option without a value", ["--daemon", "--session"], "Option '--daemon' argument is ambiguous."],
  ])("exits with code 2 for %s", async (_, args, message) => {
    const { code, stderr } = await launch({ args }).exit();
    expect(code).toBe(2);
    expect(stderr).toStartWith(`harness-host: ${message}`);
    expect(stderr).toMatch(/^[^\n]* Usage: [^\n]*\n$/);
  });

  test("exits with code 2 for a missing token", async () => {
    const { code, stderr } = await launch({ env: {} }).exit();
    expect(code).toBe(2);
    expect(stderr).toMatch(/^harness-host: TITAN_HOST_TOKEN is required\. Usage: [^\n]*\n$/);
    expect(daemon.requests).toEqual([]);
  });
});

test("ignores Bun's own config files in the working directory", async () => {
  const cwd = mkdtempSync(join(tmpdir(), "harness-host-"));
  cleanUp.push(() => rmSync(cwd, { recursive: true }));
  writeFileSync(join(cwd, ".env"), "TITAN_HOST_TOKEN=from-dotenv\n");
  writeFileSync(join(cwd, "bunfig.toml"), 'preload = ["./preload.ts"]\n');
  writeFileSync(join(cwd, "preload.ts"), 'console.log("preloaded");\n');

  const { code, stderr } = await launch({ env: {}, cwd }).exit();
  expect(code).toBe(2);
  expect(stderr).toContain("TITAN_HOST_TOKEN is required");
  expect(daemon.requests).toEqual([]);
});
