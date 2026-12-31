// Built into Bun, so not in package.json. The global WebSocket has no event giving a refused connection's HTTP status.
import WebSocket from "ws";
import { describeError } from "./describe-error.ts";
import {
  type DaemonMessage,
  decodeDaemonMessage,
  encodeHostMessage,
  type HostMessage,
  protocolVersion,
  unsupportedVersionCloseCode,
} from "./generated/host-protocol.ts";
import { DecodingError, typeName } from "./json-coding.ts";
import { type LaunchSettings, readLaunchSettings, usage } from "./launch-settings.ts";
import { Session } from "./session.ts";

const connectSeconds = 10;
const closeMilliseconds = 1000;

const closeCode = { normal: 1000, goingAway: 1001, invalidData: 1007 };

run(readSettingsOrExit());

function readSettingsOrExit(): LaunchSettings {
  try {
    return readLaunchSettings(process.argv.slice(2), process.env);
  } catch (error) {
    report(`${describeError(error).replace(/\.$/, "")}. ${usage}`);
    process.exit(2);
  }
}

function run({ daemon, sessionId, driver, token }: LaunchSettings): void {
  const socket = new WebSocket(daemon, { headers: { Authorization: `Bearer ${token}` } });
  const session = new Session(driver, send);
  let opened = false;
  let ending = false;

  const connectTimeout = setTimeout(
    () => fail(`can't reach the daemon: no answer within ${connectSeconds} seconds`),
    connectSeconds * 1000,
  );

  socket.on("open", () => {
    opened = true;
    clearTimeout(connectTimeout);
    send({ type: "register", protocolVersion, sessionId });
  });
  socket.on("unexpected-response", (_, { statusCode }) =>
    fail(
      statusCode === 401
        ? "the daemon refused the token (HTTP status 401)"
        : `the daemon answered with unexpected HTTP status ${statusCode}`,
    ),
  );
  socket.on("message", (data, isBinary) => {
    if (ending) return;
    let message: DaemonMessage;
    try {
      message = decode(data, isBinary);
    } catch (error) {
      fail(`the daemon sent a malformed message: ${describeError(error)}`, closeCode.invalidData);
      return;
    }
    switch (message.type) {
      case "command":
        session.handle(message).catch((error) => fail(describeError(error)));
        break;
      case "unknown":
        report(`ignored a message of unknown type "${typeName(message.raw)}"`);
        break;
    }
  });
  socket.on("error", (error) =>
    fail(
      `${opened ? "the connection to the daemon failed" : "can't reach the daemon"}: ${describeError(error)}`,
    ),
  );
  socket.on("close", (code, reason) => {
    if (code === closeCode.normal || code === closeCode.goingAway) return end(0);
    const problem =
      code === unsupportedVersionCloseCode
        ? `the daemon refused protocol version ${protocolVersion}`
        : `the connection to the daemon closed with code ${code}`;
    fail(reason.length > 0 ? `${problem}: ${reason}` : problem);
  });

  process.on("SIGTERM", () => end(0));
  process.on("SIGINT", () => end(0));

  function send(message: HostMessage): void {
    if (!ending) socket.send(JSON.stringify(encodeHostMessage(message)));
  }

  function fail(problem: string, socketCode?: number): void {
    if (!ending) report(problem);
    end(1, socketCode);
  }

  /** Gives an open connection a moment to close cleanly. Only the first call counts. */
  function end(exitCode: number, socketCode = closeCode.goingAway): void {
    if (ending) return;
    ending = true;
    if (socket.readyState !== WebSocket.OPEN) process.exit(exitCode);
    socket.on("close", () => process.exit(exitCode));
    setTimeout(() => process.exit(exitCode), closeMilliseconds);
    socket.close(socketCode);
  }
}

/** Throws errors that never quote the message's content. */
function decode(data: WebSocket.RawData, isBinary: boolean): DaemonMessage {
  if (isBinary) throw new DecodingError("", "expected a text frame, got a binary frame");
  let json;
  try {
    json = JSON.parse(data.toString());
  } catch {
    throw new DecodingError("", "invalid JSON");
  }
  return decodeDaemonMessage(json);
}

function report(problem: string): void {
  console.error(`harness-host: ${problem.replace(/[\s\p{Cc}]+/gu, " ").trim()}`);
}
