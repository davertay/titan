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

/** Reports an error that nothing caught. Leaves out its message, which could quote a prompt. */
export function reportUncaught(error: unknown): void {
  const isError = error instanceof Error;
  const type = isError ? error.constructor.name || "Error" : typeof error;
  handle({
    severity: "error",
    message: `Uncaught ${type}`,
    location: isError ? locateThrow(error) : undefined,
  });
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
  return frame === undefined ? undefined : locateFrame(frame);
}

/** The nearest frame in our own source, because an error's constructor or a native function can come before it. */
function locateThrow({ stack = "", message }: Error): SourceLocation | undefined {
  // The stack starts with the message, which can contain text that looks like a frame.
  const start = stack.indexOf(message);
  if (start < 0) return undefined;
  const frames = stack.slice(start + message.length).split("\n");
  return frames.map(locateFrame).find((location) => location !== undefined);
}

function locateFrame(frame: string): SourceLocation | undefined {
  const [, file, line] = frame.match(/^.*\/((?:src|test)\/[^:]+\.ts):(\d+):\d+\)?$/) ?? [];
  return file && line ? { file, line: Number(line) } : undefined;
}

function write({ severity, message, location }: Diagnostic): void {
  writeProblem(`${severity}${location ? ` at ${location.file}:${location.line}` : ""}: ${message}`);
}
