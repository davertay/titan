import { parseArgs } from "node:util";
import type { Driver } from "./driver.ts";
import { EchoDriver } from "./echo-driver.ts";

export type LaunchSettings = { daemon: string; sessionId: string; driver: Driver; token: string };

const drivers = new Map<string, () => Driver>([["echo", () => new EchoDriver()]]);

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
  const daemon = required("--daemon", values.daemon);
  const sessionId = required("--session", values.session);
  const driverName = required("--driver", values.driver);
  const makeDriver = drivers.get(driverName);
  if (!makeDriver) throw new Error(`unknown driver "${driverName}"`);

  return { daemon, sessionId, driver: makeDriver(), token: required("TITAN_HOST_TOKEN", token) };
}

function required(name: string, value: string | undefined): string {
  if (!value) throw new Error(`${name} is required`);
  return value;
}
