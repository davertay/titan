import type { JSONValue } from "./json-value.ts";

export type JSONObject = { [key: string]: JSONValue };

/** Checks a JSON value. `path` is where the value sits in the message, empty for the message itself. */
export type Decoder<T> = (value: JSONValue, path: string) => T;

export class DecodingError extends Error {
  override readonly name = "DecodingError";

  constructor(
    /** Where the bad value is, such as `event.text`. Empty for the message itself. */
    readonly path: string,
    readonly problem: string,
  ) {
    super(path === "" ? problem : `${path}: ${problem}`);
  }
}

export function any(value: JSONValue): JSONValue {
  return value;
}

export function string(value: JSONValue, path: string): string {
  if (typeof value !== "string") throw mismatch("a string", value, path);
  return value;
}

/** Rejects integers too large for a JavaScript number to hold exactly. */
export function integer(value: JSONValue, path: string): number {
  if (typeof value !== "number" || !Number.isSafeInteger(value)) throw mismatch("an integer", value, path);
  return value;
}

export function number(value: JSONValue, path: string): number {
  if (typeof value !== "number" || !Number.isFinite(value)) throw mismatch("a number", value, path);
  return value;
}

export function boolean(value: JSONValue, path: string): boolean {
  if (typeof value !== "boolean") throw mismatch("a boolean", value, path);
  return value;
}

export function object(value: JSONValue, path: string): JSONObject {
  if (typeof value !== "object" || value === null || Array.isArray(value)) {
    throw mismatch("an object", value, path);
  }
  return value;
}

export function array<T>(decode: Decoder<T>): Decoder<T[]> {
  return (value, path) => {
    if (!Array.isArray(value)) throw mismatch("an array", value, path);
    return value.map((element, index) => decode(element, `${path}[${index}]`));
  };
}

export function map<T>(decode: Decoder<T>): Decoder<{ [key: string]: T }> {
  return (value, path) =>
    Object.fromEntries(
      Object.entries(object(value, path)).map(([key, member]) => [key, decode(member, join(path, key))]),
    );
}

export function required<T>(object: JSONObject, key: string, decode: Decoder<T>, path: string): T {
  const value = member(object, key);
  if (value === undefined) throw new DecodingError(join(path, key), "missing");
  return decode(value, join(path, key));
}

/** The `type` of a message, command or event. */
export function typeName(value: JSONValue): string {
  return required(object(value, ""), "type", string, "");
}

/** Returns an object to spread, holding `key` only if the field is there and isn't `null`. */
export function optional<K extends string, T>(
  object: JSONObject,
  key: K,
  decode: Decoder<T>,
  path: string,
): { [P in K]?: T } {
  const value = member(object, key);
  if (value === undefined || value === null) return {};
  return { [key]: decode(value, join(path, key)) } as { [P in K]?: T };
}

export function encodeMap<T>(values: { [key: string]: T }, encode: (value: T) => JSONValue): JSONObject {
  return Object.fromEntries(Object.entries(values).map(([key, value]) => [key, encode(value)]));
}

/** Returns an object to spread, holding `key` only if there is a value. */
export function encodeOptional<T>(
  key: string,
  value: T | undefined,
  encode: (value: T) => JSONValue,
): JSONObject {
  return value === undefined ? {} : { [key]: encode(value) };
}

// A field can share its name with something every object inherits, such as `constructor`.
function member(object: JSONObject, key: string): JSONValue | undefined {
  return Object.hasOwn(object, key) ? object[key] : undefined;
}

function join(path: string, key: string): string {
  return path === "" ? key : `${path}.${key}`;
}

function mismatch(expected: string, value: JSONValue, path: string): DecodingError {
  const actual = value === null ? "null" : Array.isArray(value) ? "array" : typeof value;
  return new DecodingError(path, `expected ${expected}, got ${actual}`);
}
