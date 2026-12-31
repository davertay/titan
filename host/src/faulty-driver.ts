import type { Driver, DriverEvent } from "./driver.ts";
import { reportIssue } from "./report-issue.ts";

/** Reports a diagnostic for each prompt, so that tests can trigger one in the compiled host. */
export class FaultyDriver implements Driver {
  async startSession(): Promise<void> {}

  async *sendPrompt(): AsyncGenerator<DriverEvent> {
    reportIssue("the faulty driver got a prompt", "error");
  }
}
