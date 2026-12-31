import { DaemonConnection } from "./daemon-connection.ts";
import { describeError } from "./describe-error.ts";
import { type LaunchSettings, readLaunchSettings, usage } from "./launch-settings.ts";

const connection = new DaemonConnection(readSettingsOrExit(), report);
process.on("SIGTERM", () => connection.close());
process.on("SIGINT", () => connection.close());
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
