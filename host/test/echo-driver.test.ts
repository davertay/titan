import { describe, expect, test } from "bun:test";
import { EchoDriver, splitWords } from "../src/echo-driver.ts";

describe("splitWords", () => {
  test.each([
    ["", []],
    ["hello", ["hello"]],
    ["one two three", ["one ", "two ", "three"]],
    ["  one\n\n\ttwo  ", ["  one\n\n\t", "two  "]],
    [" \n ", [" \n "]],
    ["héllo 👋🏽 世界", ["héllo ", "👋🏽 ", "世界"]],
  ])("splits %j", (text, words) => {
    expect(splitWords(text)).toEqual(words);
    expect(splitWords(text).join("")).toBe(text);
  });
});

describe("EchoDriver", () => {
  test("pauses between deltas", async () => {
    const start = performance.now();
    const events = await Array.fromAsync(new EchoDriver().sendPrompt("one two three"));

    // Two pauses of 20 ms, with some slack for timer rounding.
    expect(performance.now() - start).toBeGreaterThanOrEqual(35);
    expect(events).toEqual([
      { type: "textDelta", text: "one " },
      { type: "textDelta", text: "two " },
      { type: "textDelta", text: "three" },
    ]);
  });

  test("gives no deltas for an empty prompt", async () => {
    expect(await Array.fromAsync(new EchoDriver().sendPrompt(""))).toEqual([]);
  });
});
