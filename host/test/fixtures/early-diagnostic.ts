import { DaemonConnection } from "../../src/daemon-connection.ts";
import { readLaunchSettings } from "../../src/launch-settings.ts";
import { reportIssue, sendDiagnostics } from "../../src/report-issue.ts";
import { writeProblem } from "../../src/stderr.ts";

const settings = readLaunchSettings(process.argv.slice(2), process.env);
const connection = new DaemonConnection(settings, writeProblem);
sendDiagnostics((diagnostic) => connection.sendDiagnostic(diagnostic));
reportIssue("too early", "warning");
await connection.ended;
process.exit(0);
