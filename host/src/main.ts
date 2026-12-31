import WebSocket from "ws";
import {
  decodeDaemonMessage,
  encodeHostMessage,
  type HostMessage,
  protocolVersion,
} from "./generated/host-protocol.ts";
import { type LaunchSettings, readLaunchSettings } from "./launch-settings.ts";
import { Session } from "./session.ts";

try {
  run(readLaunchSettings(process.argv.slice(2), process.env));
} catch (error) {
  fail(error);
}

function run({ daemon, sessionId, driver, token }: LaunchSettings): void {
  const socket = new WebSocket(daemon, { headers: { Authorization: `Bearer ${token}` } });
  const send = (message: HostMessage) => socket.send(JSON.stringify(encodeHostMessage(message)));
  const session = new Session(driver, send);

  socket.on("open", () => send({ type: "register", protocolVersion, sessionId }));
  socket.on("message", (data) => {
    try {
      const message = decodeDaemonMessage(JSON.parse(data.toString()));
      if (message.type === "command") session.handle(message).catch(fail);
    } catch (error) {
      fail(error);
    }
  });
  socket.on("error", fail);
  socket.on("close", (code) => {
    if (code === 1000 || code === 1001) process.exit(0);
    fail(new Error(`the connection to the daemon closed with code ${code}`));
  });
}

function fail(error: unknown): never {
  console.error(`harness-host: ${error instanceof Error ? error.message : error}`);
  process.exit(1);
}
