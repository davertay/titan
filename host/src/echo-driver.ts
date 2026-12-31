import type { Driver, DriverEvent } from "./driver.ts";

const pauseMilliseconds = 20;

/** Streams each prompt back, one word at a time. */
export class EchoDriver implements Driver {
  async startSession(): Promise<void> {}

  async *sendPrompt(text: string): AsyncGenerator<DriverEvent> {
    for (const [index, word] of splitWords(text).entries()) {
      if (index > 0) await Bun.sleep(pauseMilliseconds);
      yield { type: "textDelta", text: word };
    }
  }
}

/** Keeps all whitespace, so the pieces join back into the exact text. */
export function splitWords(text: string): string[] {
  return text.match(/\s*\S+\s*|\s+/g) ?? [];
}
