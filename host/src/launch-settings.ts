import { parseArgs } from "node:util";
import type { Driver } from "./driver.ts";
import { EchoDriver } from "./echo-driver.ts";
import { FaultyDriver } from "./faulty-driver.ts";

export type LaunchSettings = { daemon: string; sessionId: string; driver: Driver; token: string };

const drivers = new Map<string, () => Driver>([["echo", () => new EchoDriver()]]);
/** Left out of the usage text. */
const testDrivers = new Map<string, () => Driver>([["faulty", () => new FaultyDriver()]]);

export const usage = `Usage: TITAN_HOST_TOKEN=<token> harness-host --daemon <WebSocket URL> --session <id> --driver <${[...drivers.keys()].join("|")}>`;

/** Removes the token from `env`, so that processes started with `env` don't inherit it. */
export function readLaunchSettings(
  args: string[],
  env: { [name: string]: string | undefined },
): LaunchSettings {
  const token = env.TITAN_HOST_TOKEN;
  delete env.TITAN_HOST_TOKEN;

  const { values } = parseArgs({
    args,
    options: {
      daemon: { type: "string" },
      session: { type: "string" },
      driver: { type: "string" },
    },
  });
  const daemon = checkURL(required("--daemon", values.daemon));
  const sessionId = required("--session", values.session);
  const driverName = required("--driver", values.driver);
  const makeDriver = drivers.get(driverName) ?? testDrivers.get(driverName);
  if (!makeDriver) throw new Error(`unknown driver "${driverName}"`);

  return { daemon, sessionId, driver: makeDriver(), token: checkToken(required("TITAN_HOST_TOKEN", token)) };
}

function checkURL(value: string): string {
  const url = URL.parse(value);
  if (!url || !["ws:", "wss:"].includes(url.protocol) || value.includes("#")) {
    throw new Error("--daemon must be a ws:// or wss:// URL without a fragment");
  }
  return value;
}

function checkToken(token: string): string {
  if (!/^[\x21-\x7e]+$/.test(token)) {
    throw new Error("TITAN_HOST_TOKEN must be printable ASCII without spaces");
  }
  return token;
}

function required(name: string, value: string | undefined): string {
  if (!value) throw new Error(`${name} is required`);
  return value;
}
