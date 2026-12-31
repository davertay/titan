import { writeProblem } from "./stderr.ts";

export type Severity = "warning" | "error";
export type SourceLocation = { file: string; line: number };
export type Diagnostic = { severity: Severity; message: string; location: SourceLocation | undefined };

let handle: (diagnostic: Diagnostic) => void = write;

/**
 * Never put a token or prompt text in the message. Call this as a statement: `return reportIssue(…)` and
 * `() => reportIssue(…)` are tail calls, which drop the caller from the stack and can give the wrong location.
 */
export function reportIssue(message: string, severity: Severity): void {
  const trace: { stack?: string } = {};
  Error.captureStackTrace(trace, reportIssue);
  handle({ severity, message, location: locateCaller(trace.stack ?? "") });
}

/** Replaces writing to stderr, so that tests can record diagnostics. */
export function setDiagnosticHandler(handler: (diagnostic: Diagnostic) => void): void {
  handle = handler;
}

/** Also sends each diagnostic, after writing it to stderr. `send` must not wait, and its failures are ignored. */
export function sendDiagnostics(send: (diagnostic: Diagnostic) => void): void {
  setDiagnosticHandler((diagnostic) => {
    write(diagnostic);
    try {
      send(diagnostic);
    } catch {}
  });
}

/** Undefined unless the first frame is in our own source, as it isn't in a build without a source map. */
export function locateCaller(stack: string): SourceLocation | undefined {
  const frame = stack.split("\n").find((line) => /^\s*at /.test(line));
  const [, file, line] = frame?.match(/^.*\/((?:src|test)\/[^:]+\.ts):(\d+):\d+\)?$/) ?? [];
  return file && line ? { file, line: Number(line) } : undefined;
}

function write({ severity, message, location }: Diagnostic): void {
  writeProblem(`${severity}${location ? ` at ${location.file}:${location.line}` : ""}: ${message}`);
}
