import { afterEach, beforeEach, describe, expect, test } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { type HostMessage, protocolVersion } from "../src/generated/host-protocol.ts";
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
  env = { TITAN_HOST_TOKEN: token },
  cwd,
}: { env?: Record<string, string>; cwd?: string } = {}) {
  const host = Bun.spawn([executable, "--daemon", daemon.url, "--session", "s1", "--driver", "echo"], {
    env,
    cwd,
    stdout: "pipe",
    stderr: "pipe",
  });
  cleanUp.push(() => host.kill("SIGKILL"));
  return {
    async exit() {
      const [code, stdout, stderr] = await Promise.all([host.exited, host.stdout.text(), host.stderr.text()]);
      expect(stdout + stderr).not.toContain(token);
      return { code, stdout, stderr };
    },
  };
}

async function launchAndStartSession() {
  const host = launch();
  await daemon.next();
  await daemon.run("c1", { type: "startSession" });
  return host;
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

describe("exiting", () => {
  test.each([1000, 1001])("exits with code 0 when the daemon closes with %d", async (closeCode) => {
    const host = await launchAndStartSession();
    daemon.close(closeCode);

    expect(await host.exit()).toEqual({ code: 0, stdout: "", stderr: "" });
  });

  test("exits with an error when the connection drops", async () => {
    const host = await launchAndStartSession();
    daemon.drop();

    const { code, stdout, stderr } = await host.exit();
    expect({ code, stdout }).toEqual({ code: 1, stdout: "" });
    expect(stderr).toContain("closed with code 1006");
  });
});

test("ignores Bun's own config files in the working directory", async () => {
  const cwd = mkdtempSync(join(tmpdir(), "harness-host-"));
  cleanUp.push(() => rmSync(cwd, { recursive: true }));
  writeFileSync(join(cwd, ".env"), "TITAN_HOST_TOKEN=from-dotenv\n");
  writeFileSync(join(cwd, "bunfig.toml"), 'preload = ["./preload.ts"]\n');
  writeFileSync(join(cwd, "preload.ts"), 'console.log("preloaded");\n');

  const { code, stdout, stderr } = await launch({ env: {}, cwd }).exit();
  expect({ code, stdout }).toEqual({ code: 1, stdout: "" });
  expect(stderr).toContain("TITAN_HOST_TOKEN is required");
  expect(daemon.requests).toEqual([]);
});
