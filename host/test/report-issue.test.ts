import { describe, expect, test } from "bun:test";
import { join } from "node:path";
import { locateCaller, reportIssue, reportUncaught } from "../src/report-issue.ts";
import { expectDiagnostics } from "./diagnostics.ts";

test("records the severity, message and caller's location", () => {
  const [, line] = new Error().stack?.match(/report-issue\.test\.ts:(\d+)/) ?? [];
  reportIssue("first", "warning");
  reportIssue("second", "error");

  const file = "test/report-issue.test.ts";
  expectDiagnostics(
    { severity: "warning", message: "first", location: { file, line: Number(line) + 1 } },
    { severity: "error", message: "second", location: { file, line: Number(line) + 2 } },
  );
});

test.each([
  ["a mapped frame in the compiled host", "Error\n    at send (../src/session.ts:7:5)", "src/session.ts", 7],
  ["an anonymous frame", "Error\n    at ../src/main.ts:11:18", "src/main.ts", 11],
  ["an absolute path", "Error\n    at f (/a b/src/host/src/generated/x.ts:3:1)", "src/generated/x.ts", 3],
])("locates %s", (_, stack, file, line) => {
  expect(locateCaller(stack)).toEqual({ file, line });
});

test.each([
  ["an unmapped frame in the compiled host", "Error\n    at send (/$bunfs/root/harness-host:20:10)"],
  ["a native caller", "Error\n    at map (native:1:11)\n    at f (../src/session.ts:7:5)"],
  ["an empty stack", "Error"],
])("leaves out the location for %s", (_, stack) => {
  expect(locateCaller(stack)).toBeUndefined();
});

describe("uncaught errors", () => {
  class CustomError extends Error {}

  function errorWithStack(error: Error, ...frames: string[]): Error {
    error.stack = [`Error: ${error.message}`, ...frames.map((frame) => `    at ${frame}`)].join("\n");
    return error;
  }

  test("skips frames that aren't in our own source", () => {
    reportUncaught(
      errorWithStack(
        new CustomError("secret"),
        "new CustomError (unknown:1:28)",
        "map (native:1:11)",
        "f (../src/session.ts:7:5)",
      ),
    );

    expectDiagnostics({
      severity: "error",
      message: "Uncaught CustomError",
      location: { file: "src/session.ts", line: 7 },
    });
  });

  test("never takes the location from the message", () => {
    const error = errorWithStack(new Error("hi\n    at f (/src/secret.ts:1:1)"), "f (../src/session.ts:7:5)");
    reportUncaught(error);
    error.message = "changed";
    reportUncaught(error);

    expectDiagnostics({ location: { file: "src/session.ts", line: 7 } }, { location: undefined });
  });

  test.each([
    ["secret", "string"],
    [undefined, "undefined"],
    [{ message: "secret" }, "object"],
  ])("gives only the type of %p", (thrown, type) => {
    reportUncaught(thrown);

    expectDiagnostics({ severity: "error", message: `Uncaught ${type}`, location: undefined });
  });
});

test("an unexpected diagnostic fails only the test that caused it", async () => {
  const run = Bun.spawn([process.execPath, "test", "./test/fixtures/unexpected-diagnostic.ts"], {
    cwd: join(import.meta.dir, ".."),
    stdout: "ignore",
    stderr: "pipe",
  });
  const output = await run.stderr.text();

  expect(await run.exited).toBe(1);
  expect(output).toContain("Unexpected diagnostics:");
  expect(output).toContain("(fail) culprit");
  expect(output).toMatch(/\b2 pass\n\s*1 fail\n/);
});

test("a failed send causes no other diagnostic and doesn't throw", async () => {
  const run = Bun.spawn([process.execPath, join(import.meta.dir, "fixtures/failing-send.ts")], {
    stdout: "ignore",
    stderr: "pipe",
  });

  expect(await run.stderr.text()).toMatch(
    /^harness-host: error at \S+: first\nharness-host: error at \S+: second\n$/,
  );
  expect(await run.exited).toBe(0);
});
