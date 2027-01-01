import { test } from "bun:test";
import { reportIssue } from "../../src/report-issue.ts";

test("before", () => {});

test("culprit", () => {
  reportIssue("unexpected", "warning");
});

test("after", () => {});
