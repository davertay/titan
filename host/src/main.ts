import { DaemonConnection } from "./daemon-connection.ts";
import { describeError } from "./describe-error.ts";
import { type LaunchSettings, readLaunchSettings, usage } from "./launch-settings.ts";
import { reportUncaught, sendDiagnostics } from "./report-issue.ts";
import { writeProblem } from "./stderr.ts";

let connection: DaemonConnection | undefined;

// Handlers come first: a signal that arrives once connected must not kill the process.
process.on("SIGTERM", () => connection?.close());
process.on("SIGINT", () => connection?.close());
process.on("uncaughtException", crash);
process.on("unhandledRejection", crash);
connection = new DaemonConnection(readSettingsOrExit(), writeProblem);
sendDiagnostics((diagnostic) => connection?.sendDiagnostic(diagnostic));
process.exit((await connection.ended) === "closed" ? 0 : 1);

/** Exits with code 1, once the connection has closed, because the host's state can't be trusted any more. */
function crash(error: unknown): void {
  try {
    reportUncaught(error);
  } finally {
    if (!connection) process.exit(1);
    connection.abort();
  }
}

function readSettingsOrExit(): LaunchSettings {
  try {
    return readLaunchSettings(process.argv.slice(2), process.env);
  } catch (error) {
    writeProblem(`${describeError(error).replace(/\.$/, "")}. ${usage}`);
    process.exit(2);
  }
}
