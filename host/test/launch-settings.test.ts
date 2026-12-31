import { expect, test } from "bun:test";
import { EchoDriver } from "../src/echo-driver.ts";
import { readLaunchSettings } from "../src/launch-settings.ts";

const settings = { daemon: "ws://127.0.0.1:8482/host", session: "s1", driver: "echo" };

function args(values: { [name: string]: string }): string[] {
  return Object.entries(values).flatMap(([name, value]) => [`--${name}`, value]);
}

test("reads the settings and removes the token from the environment", () => {
  const env = { TITAN_HOST_TOKEN: "secret", PATH: "/usr/bin" };

  expect(readLaunchSettings(args(settings), env)).toEqual({
    daemon: "ws://127.0.0.1:8482/host",
    sessionId: "s1",
    driver: expect.any(EchoDriver),
    token: "secret",
  });
  expect(env).toEqual({ PATH: "/usr/bin" } as typeof env);
});

test.each(["daemon", "session", "driver"] as const)("requires --%s", (name) => {
  const { [name]: _, ...rest } = settings;

  expect(() => readLaunchSettings(args(rest), { TITAN_HOST_TOKEN: "secret" })).toThrow(
    `--${name} is required`,
  );
});

test("requires the token", () => {
  expect(() => readLaunchSettings(args(settings), {})).toThrow("TITAN_HOST_TOKEN is required");
});

test("rejects an unknown driver", () => {
  expect(() =>
    readLaunchSettings(args({ ...settings, driver: "other" }), { TITAN_HOST_TOKEN: "secret" }),
  ).toThrow('unknown driver "other"');
});
