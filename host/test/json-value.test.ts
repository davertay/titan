import { expect, test } from "bun:test";
import type { JSONValue } from "../src/json-value.ts";

test("covers every kind of JSON value", () => {
  const text =
    '{"null":null,"true":true,"zero":0,"half":0.5,"text":"1","list":[1,[],{}],"object":{"a":false}}';
  const value: JSONValue = {
    null: null,
    true: true,
    zero: 0,
    half: 0.5,
    text: "1",
    list: [1, [], {}],
    object: { a: false },
  };

  expect(JSON.parse(text)).toEqual(value);
  expect(JSON.stringify(value)).toBe(text);
});

test("rejects values JSON can't represent", () => {
  // @ts-expect-error
  const missing: JSONValue = undefined;
  // @ts-expect-error
  const nested: JSONValue = { list: [undefined] };
  // @ts-expect-error
  const bigint: JSONValue = 1n;
  // @ts-expect-error
  const callback: JSONValue = () => null;

  expect([missing, nested, bigint, callback]).toHaveLength(4);
});
