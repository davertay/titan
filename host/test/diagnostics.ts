import { afterEach, expect } from "bun:test";
import { type Diagnostic, setDiagnosticHandler } from "../src/report-issue.ts";

const recorded: Diagnostic[] = [];

setDiagnosticHandler((diagnostic) => recorded.push(diagnostic));

afterEach(() => {
  const unexpected = recorded.splice(0);
  if (unexpected.length > 0) throw new Error(`Unexpected diagnostics: ${JSON.stringify(unexpected)}`);
});

/** Checks every diagnostic the test has caused since the last call. Any it doesn't check fail the test. */
export function expectDiagnostics(...expected: Partial<Diagnostic>[]): void {
  expect(recorded.splice(0)).toMatchObject(expected);
}
