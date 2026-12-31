import { DaemonConnection } from "./daemon-connection.ts";
import { describeError } from "./describe-error.ts";
import { type LaunchSettings, readLaunchSettings, usage } from "./launch-settings.ts";

// Handlers come first: a signal that arrives once connected must not kill the process.
process.on("SIGTERM", () => connection.close());
process.on("SIGINT", () => connection.close());
const connection = new DaemonConnection(readSettingsOrExit(), report);
process.exit((await connection.ended) === "closed" ? 0 : 1);

function readSettingsOrExit(): LaunchSettings {
  try {
    return readLaunchSettings(process.argv.slice(2), process.env);
  } catch (error) {
    report(`${describeError(error).replace(/\.$/, "")}. ${usage}`);
    process.exit(2);
  }
}

function report(problem: string): void {
  console.error(`harness-host: ${problem.replace(/[\s\p{Cc}]+/gu, " ").trim()}`);
}
