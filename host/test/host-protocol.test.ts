import { describe, expect, test } from "bun:test";
import {
  decodeDaemonMessage,
  decodeHostMessage,
  encodeDaemonMessage,
  encodeHostMessage,
  heartbeatIntervalSeconds,
  type HostEvent,
  maxHostMessageBytes,
  protocolVersion,
  reconnectLimitMinutes,
  unsupportedVersionCloseCode,
} from "../src/generated/host-protocol.ts";
import { DecodingError } from "../src/json-coding.ts";
import type { JSONValue } from "../src/json-value.ts";
import { example, examples, roundTrip } from "./examples.ts";

describe("examples", () => {
  test.each(examples("known"))("known: $name", (item) => {
    const { encoded, hasUnknown } = roundTrip(item);
    expect(hasUnknown).toBe(false);
    expect(encoded).toStrictEqual(item.json);
  });

  test.each(examples("unknown"))("unknown: $name", (item) => {
    const { encoded, hasUnknown } = roundTrip(item);
    expect(hasUnknown).toBe(true);
    expect(encoded).toStrictEqual(item.json);
  });

  test.each(examples("invalid"))("invalid: $name", (item) => {
    expect(() => roundTrip(item)).toThrow(DecodingError);
  });
});

test("has the protocol's constants", () => {
  expect(protocolVersion).toBe(1);
  expect(unsupportedVersionCloseCode).toBe(4001);
  expect(maxHostMessageBytes).toBe(65_536);
  expect(heartbeatIntervalSeconds).toBe(15);
  expect(reconnectLimitMinutes).toBe(5);
});

describe("unknown types", () => {
  test("a message keeps its JSON", () => {
    const toHost = example("unknown", "daemon-to-host", "message.json");
    expect(decodeDaemonMessage(toHost)).toStrictEqual({ type: "unknown", raw: toHost });

    const toDaemon = example("unknown", "host-to-daemon", "message.json");
    expect(decodeHostMessage(toDaemon)).toStrictEqual({ type: "unknown", raw: toDaemon });
  });

  test("a command keeps the message's id", () => {
    const message = decodeDaemonMessage(example("unknown", "daemon-to-host", "command.json"));
    expect(message).toMatchObject({
      type: "command",
      id: "c9",
      command: { type: "unknown", raw: { type: "steer" } },
    });
  });

  test("an event keeps the message's seq and commandId", () => {
    const message = decodeHostMessage(example("unknown", "host-to-daemon", "event.json"));
    expect(message).toMatchObject({
      type: "event",
      seq: 7,
      commandId: "c9",
      event: { type: "unknown", raw: { type: "toolCall" } },
    });
  });

  test("a message whose type is literally unknown keeps its JSON", () => {
    const json: JSONValue = { type: "unknown", raw: 1, extra: [null] };
    const message = decodeHostMessage(json);
    expect(message).toStrictEqual({ type: "unknown", raw: json });
    expect(encodeHostMessage(message)).toStrictEqual(json);
  });
});

test("unknown enum values are kept", () => {
  expect(decodeHostMessage(example("unknown", "host-to-daemon", "event-turn-end-reason.json"))).toStrictEqual(
    {
      type: "event",
      seq: 8,
      commandId: "c9",
      event: { type: "turnEnd", reason: "cancelled" },
    },
  );
  expect(decodeHostMessage(example("unknown", "host-to-daemon", "event-error-code.json"))).toStrictEqual({
    type: "event",
    seq: 9,
    commandId: "c9",
    event: { type: "error", code: "rateLimited", message: "Try again later" },
  });
});

test("extra fields on known types are ignored", () => {
  const message = decodeDaemonMessage({
    type: "command",
    id: "c1",
    extra: 1,
    command: { type: "startSession", extra: { a: null } },
  });
  expect(message).toStrictEqual({ type: "command", id: "c1", command: { type: "startSession" } });
  expect(encodeDaemonMessage(message)).toStrictEqual({
    type: "command",
    id: "c1",
    command: { type: "startSession" },
  });
});

describe("errors name the path", () => {
  const event = { type: "event", seq: 1, commandId: "c1" };
  const cases: [JSONValue, string, string][] = [
    [[], "", "expected an object, got array"],
    [{}, "type", "type: missing"],
    [{ ...event, seq: "1" }, "seq", "seq: expected an integer, got string"],
    [{ ...event, event: null }, "event", "event: expected an object, got null"],
    [{ ...event, event: { type: 1 } }, "event.type", "event.type: expected a string, got number"],
    [{ ...event, event: { type: "textDelta" } }, "event.text", "event.text: missing"],
    [
      { ...event, event: { type: "turnEnd", reason: false } },
      "event.reason",
      "event.reason: expected a string, got boolean",
    ],
  ];

  test.each(cases)("%j", (json, path, message) => {
    const error = thrownBy(() => decodeHostMessage(json));
    expect(error).toBeInstanceOf(DecodingError);
    expect(error).toMatchObject({ path, message });
  });
});

test("the compiler checks that a switch covers every type", () => {
  function complete(event: HostEvent): string {
    switch (event.type) {
      case "sessionStarted":
      case "textDelta":
      case "turnEnd":
      case "error":
        return event.type;
      case "unknown":
        return JSON.stringify(event.raw);
      default:
        return event satisfies never;
    }
  }

  function withoutUnknown(event: HostEvent): string {
    switch (event.type) {
      case "sessionStarted":
      case "textDelta":
      case "turnEnd":
      case "error":
        return event.type;
      default:
        // @ts-expect-error
        event satisfies never;
        return "not covered";
    }
  }

  const event: HostEvent = { type: "unknown", raw: { type: "toolCall" } };
  expect(complete(event)).toBe('{"type":"toolCall"}');
  expect(withoutUnknown(event)).toBe("not covered");
});

function thrownBy(run: () => unknown): unknown {
  try {
    run();
  } catch (error) {
    return error;
  }
  throw new Error("Nothing was thrown");
}
