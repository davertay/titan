import { expect, test } from "bun:test";
import { EchoDriver } from "../src/echo-driver.ts";
import { FaultyDriver } from "../src/faulty-driver.ts";
import { readLaunchSettings, usage } from "../src/launch-settings.ts";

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

test("accepts the faulty driver but leaves it out of the usage text", () => {
  const { driver } = readLaunchSettings(args({ ...settings, driver: "faulty" }), {
    TITAN_HOST_TOKEN: "secret",
  });

  expect(driver).toBeInstanceOf(FaultyDriver);
  expect(usage).toEndWith("--driver <echo>");
});

test("rejects an unknown driver", () => {
  expect(() =>
    readLaunchSettings(args({ ...settings, driver: "other" }), { TITAN_HOST_TOKEN: "secret" }),
  ).toThrow('unknown driver "other"');
});

test.each(["127.0.0.1:8482/host", "http://127.0.0.1:8482/host", "ws://", "ws://127.0.0.1/host#x"])(
  "rejects the daemon URL %s",
  (daemon) => {
    expect(() => readLaunchSettings(args({ ...settings, daemon }), { TITAN_HOST_TOKEN: "secret" })).toThrow(
      "--daemon must be a ws:// or wss:// URL",
    );
  },
);

test.each(["sec\nret", "sec ret", "sécret"])("rejects the token %j without printing it", (token) => {
  expect(() => readLaunchSettings(args(settings), { TITAN_HOST_TOKEN: token })).toThrow(
    /^TITAN_HOST_TOKEN must be printable ASCII without spaces$/,
  );
});
