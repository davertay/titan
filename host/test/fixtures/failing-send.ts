import { reportIssue, sendDiagnostics } from "../../src/report-issue.ts";

sendDiagnostics(() => {
  throw new Error("can't send");
});
reportIssue("first", "error");
reportIssue("second", "error");
