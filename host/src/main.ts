import { DaemonConnection } from "./daemon-connection.ts";
import { DaemonLink } from "./daemon-link.ts";
import { describeError } from "./describe-error.ts";
import { type LaunchSettings, readLaunchSettings, usage } from "./launch-settings.ts";
import { reportUncaught, sendDiagnostics } from "./report-issue.ts";
import { Session } from "./session.ts";
import { writeProblem } from "./stderr.ts";

let link: DaemonLink | undefined;

// Handlers come first: a signal that arrives once connected must not kill the process.
process.on("SIGTERM", () => link?.close());
process.on("SIGINT", () => link?.close());
process.on("uncaughtException", crash);
process.on("unhandledRejection", crash);
const settings = readSettingsOrExit();
const session = new Session(settings.sessionId, settings.driver);
link = new DaemonLink((listener) => new DaemonConnection(settings, session, listener), writeProblem);
sendDiagnostics((diagnostic) => link?.sendDiagnostic(diagnostic));
process.exit((await link.ended) === "closed" ? 0 : 1);

/** Exits with code 1, once any connection has closed, because the host's state can't be trusted any more. */
function crash(error: unknown): void {
  reportUncaught(error);
  if (!link) process.exit(1);
  link.abort();
}

function readSettingsOrExit(): LaunchSettings {
  try {
    return readLaunchSettings(process.argv.slice(2), process.env);
  } catch (error) {
    writeProblem(`${describeError(error).replace(/\.$/, "")}. ${usage}`);
    process.exit(2);
  }
}
