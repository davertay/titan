import { describe, expect, test } from "bun:test";
import * as coding from "../src/json-coding.ts";
import type { JSONValue } from "../src/json-value.ts";

describe("numbers", () => {
  test("an integer can be written with a zero fraction or an exponent", () => {
    expect(coding.integer(JSON.parse("1.0"), "")).toBe(1);
    expect(coding.integer(JSON.parse("1e2"), "")).toBe(100);
  });

  test.each(["1.5", "9007199254740992", "1e999", '"1"', "true", "null"])("%s is not an integer", (text) => {
    expect(() => coding.integer(JSON.parse(text), "")).toThrow("expected an integer");
  });

  test("a number must be finite", () => {
    expect(coding.number(1.5, "")).toBe(1.5);
    expect(() => coding.number(JSON.parse("1e999"), "")).toThrow("expected a number");
  });
});

test("a boolean isn't a number or string", () => {
  expect(coding.boolean(false, "")).toBe(false);
  expect(() => coding.boolean(0, "")).toThrow("expected a boolean, got number");
  expect(() => coding.boolean("true", "")).toThrow("expected a boolean, got string");
});

describe("optional fields", () => {
  test("a present value is decoded and encoded", () => {
    expect(coding.optional({ a: "x" }, "a", coding.string, "")).toStrictEqual({ a: "x" });
    expect(coding.encodeOptional("a", "x", (value) => value)).toStrictEqual({ a: "x" });
  });

  test("missing, null and undefined are left out", () => {
    expect(coding.optional({}, "a", coding.string, "")).toStrictEqual({});
    expect(coding.optional({ a: null }, "a", coding.string, "")).toStrictEqual({});
    expect(coding.encodeOptional("a", undefined, (value: string) => value)).toStrictEqual({});
  });

  test("a mistyped value is an error", () => {
    expect(() => coding.optional({ a: 1 }, "a", coding.string, "event")).toThrow(
      "event.a: expected a string, got number",
    );
  });
});

test("a required JSON value can be null but not missing", () => {
  expect(coding.required({ a: null }, "a", coding.any, "")).toBeNull();
  expect(() => coding.required({}, "a", coding.any, "")).toThrow("a: missing");
});

test("names every object inherits don't count as fields", () => {
  expect(() => coding.required({}, "constructor", coding.any, "")).toThrow("constructor: missing");
  expect(coding.optional({}, "constructor", coding.any, "")).toStrictEqual({});
});

test("arrays and maps name the bad element", () => {
  const decode = coding.map(coding.array(coding.integer));
  expect(decode({ a: [1, 2], b: [] }, "")).toStrictEqual({ a: [1, 2], b: [] });
  expect(() => decode({ a: [1, "2"] }, "event.counts")).toThrow("event.counts.a[1]: expected an integer");
});

test("maps keep a __proto__ key", () => {
  const json: JSONValue = JSON.parse('{"__proto__":1}');
  const decoded = coding.map(coding.integer)(json, "");
  expect(JSON.stringify(coding.encodeMap(decoded, (value) => value))).toBe('{"__proto__":1}');
});
