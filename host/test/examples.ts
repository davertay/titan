import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import {
  type DaemonMessage,
  decodeDaemonMessage,
  decodeHostMessage,
  encodeDaemonMessage,
  encodeHostMessage,
  type DiagnosticSeverity,
  type ErrorCode,
  type HostCommand,
  type HostEvent,
  type HostMessage,
  type TurnEndReason,
} from "../src/generated/host-protocol.ts";
import type { JSONValue } from "../src/json-value.ts";

const root = join(import.meta.dir, "../../protocol/examples");
const directions = ["daemon-to-host", "host-to-daemon"] as const;

export type Folder = "known" | "unknown" | "invalid";
export type Direction = (typeof directions)[number];
export type Example = { name: string; direction: Direction; json: JSONValue };

export function examples(folder: Folder): Example[] {
  return directions.flatMap((direction) => {
    const files = readdirSync(join(root, folder, direction)).filter((file) => file.endsWith(".json"));
    if (files.length === 0) throw new Error(`No examples in ${folder}/${direction}`);
    return files.sort().map((file) => ({
      name: `${direction}/${file}`,
      direction,
      json: example(folder, direction, file),
    }));
  });
}

export function example(folder: Folder, direction: Direction, file: string): JSONValue {
  return JSON.parse(readFileSync(join(root, folder, direction, file), "utf8"));
}

export function roundTrip({ direction, json }: Example): { encoded: JSONValue; hasUnknown: boolean } {
  switch (direction) {
    case "daemon-to-host": {
      const message = decodeDaemonMessage(json);
      return { encoded: encodeDaemonMessage(message), hasUnknown: daemonMessageHasUnknown(message) };
    }
    case "host-to-daemon": {
      const message = decodeHostMessage(json);
      return { encoded: encodeHostMessage(message), hasUnknown: hostMessageHasUnknown(message) };
    }
  }
}

// The message switches have no default, so the type check fails until a new type is considered here.

function daemonMessageHasUnknown(message: DaemonMessage): boolean {
  switch (message.type) {
    case "command":
      return commandHasUnknown(message.command);
    case "resume":
    case "acknowledgement":
    case "heartbeat":
      return false;
    case "unknown":
      return true;
  }
}

function hostMessageHasUnknown(message: HostMessage): boolean {
  switch (message.type) {
    case "register":
    case "heartbeat":
      return false;
    case "event":
      return eventHasUnknown(message.event);
    case "diagnostic":
      return severityIsUnknown(message.severity);
    case "unknown":
      return true;
  }
}

function commandHasUnknown(command: HostCommand): boolean {
  switch (command.type) {
    case "startSession":
    case "sendPrompt":
      return false;
    case "unknown":
      return true;
  }
}

function eventHasUnknown(event: HostEvent): boolean {
  switch (event.type) {
    case "sessionStarted":
    case "textDelta":
      return false;
    case "turnEnd":
      return turnEndReasonIsUnknown(event.reason);
    case "error":
      return errorCodeIsUnknown(event.code);
    case "unknown":
      return true;
  }
}

function severityIsUnknown(severity: DiagnosticSeverity): boolean {
  const known: DiagnosticSeverity[] = ["warning", "error"];
  return !known.includes(severity);
}

function turnEndReasonIsUnknown(reason: TurnEndReason): boolean {
  const known: TurnEndReason[] = ["completed"];
  return !known.includes(reason);
}

function errorCodeIsUnknown(code: ErrorCode): boolean {
  const known: ErrorCode[] = ["unsupportedCommand", "invalidCommand", "driverFailed"];
  return !known.includes(code);
}
