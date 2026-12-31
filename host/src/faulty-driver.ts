import type { Driver, DriverEvent } from "./driver.ts";
import { reportIssue } from "./report-issue.ts";

/**
 * Lets tests trigger problems in the compiled host. A prompt starting with `throw` or `reject` causes an uncaught
 * exception or an unhandled rejection outside the turn, which never ends. Any other prompt reports a diagnostic.
 */
export class FaultyDriver implements Driver {
  async startSession(): Promise<void> {}

  async *sendPrompt(text: string): AsyncGenerator<DriverEvent> {
    switch (text.split(/\s/, 1)[0]) {
      case "throw":
        setTimeout(() => {
          throw new TypeError(text);
        });
        return await new Promise<never>(() => {});
      case "reject":
        void Promise.reject(new RangeError(text));
        return await new Promise<never>(() => {});
      default:
        reportIssue("the faulty driver got a prompt", "error");
    }
  }
}
