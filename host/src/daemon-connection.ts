// Built into Bun, so not in package.json. The global WebSocket has no event giving a refused connection's HTTP status.
import WebSocket from "ws";
import { afterAwake } from "./awake-timer.ts";
import { describeError } from "./describe-error.ts";
import {
  type DaemonMessage,
  decodeDaemonMessage,
  encodeHostMessage,
  heartbeatIntervalSeconds,
  maxHostMessageBytes,
  protocolVersion,
  unsupportedVersionCloseCode,
} from "./generated/host-protocol.ts";
import { DecodingError, typeName } from "./json-coding.ts";
import type { JSONValue } from "./json-value.ts";
import type { LaunchSettings } from "./launch-settings.ts";
import type { Diagnostic } from "./report-issue.ts";
import type { Send, Session } from "./session.ts";

const connectTimeoutMilliseconds = 10_000;
const closeTimeoutMilliseconds = 1000;
const heartbeatMilliseconds = heartbeatIntervalSeconds * 1000;
const silenceLimitMilliseconds = 2 * heartbeatMilliseconds;

/** JSON takes at most 6 bytes for each UTF-16 unit, so this stays within `maxHostMessageBytes`. */
const maxDiagnosticLength = 8192;

const closeCode = { normal: 1000, goingAway: 1001, invalidData: 1007 };

/** Only after "lost" is it worth connecting again. */
export type ConnectionOutcome = "closed" | "failed" | "lost";

export type ConnectionListener = {
  /** Gets each problem as it happens, including the one behind a "failed" or "lost" outcome. */
  report(problem: string): void;
  /** The daemon accepted the registration, and the session has resent what the daemon didn't have. */
  onResume(): void;
};

type EndOptions = { socketCode?: number; closeCleanly?: boolean };

/** Connects to the daemon, registers, and is attached to a session until either side ends the connection. */
export class DaemonConnection {
  readonly #ended = Promise.withResolvers<ConnectionOutcome>();
  readonly #socket: WebSocket;
  readonly #session: Session;
  readonly #token: string;
  readonly #listener: ConnectionListener;
  #registered = false;
  #ending = false;
  #cancelSilenceLimit = () => {};

  constructor(
    { daemon, token }: Pick<LaunchSettings, "daemon" | "token">,
    session: Session,
    listener: ConnectionListener,
  ) {
    this.#session = session;
    this.#token = token;
    this.#listener = listener;
    this.#socket = new WebSocket(daemon, { headers: { Authorization: `Bearer ${token}` } });
    this.#watchConnecting();
    this.#socket.on("message", (data, isBinary) => this.#receive(data, isBinary));
    this.#socket.on("close", (code, reason) => this.#handleClose(code, reason));
  }

  get ended(): Promise<ConnectionOutcome> {
    return this.#ended.promise;
  }

  /** Does nothing if the connection is already ending. */
  close(): void {
    this.#end("closed");
  }

  /** Does nothing unless the host is registered. */
  sendDiagnostic({ severity, message, location }: Diagnostic): void {
    if (!this.#registered) return;
    // The daemon redacts the token too, but can't recognize one that was cut short.
    const redacted = message.replaceAll(this.#token, "<token>");
    // The daemon can't decode half of a surrogate pair.
    const text = redacted.slice(0, maxDiagnosticLength).toWellFormed();
    this.#send({ type: "diagnostic", severity, message: text, ...location });
  }

  #watchConnecting(): void {
    let opened = false;
    const timeout = setTimeout(
      () =>
        this.#lose(`can't reach the daemon: no answer within ${connectTimeoutMilliseconds / 1000} seconds`),
      connectTimeoutMilliseconds,
    );
    void this.ended.then(() => clearTimeout(timeout));
    this.#socket.on("open", () => {
      if (this.#ending) return;
      opened = true;
      clearTimeout(timeout);
      this.#send({ type: "register", protocolVersion, sessionId: this.#session.id });
      this.#registered = true;
      this.#startHeartbeats();
    });
    this.#socket.on("unexpected-response", (_, { statusCode }) => {
      if (statusCode === 401) this.#fail("the daemon refused the token (HTTP status 401)");
      else this.#lose(`the daemon answered with unexpected HTTP status ${statusCode}`);
    });
    this.#socket.on("error", (error) =>
      this.#lose(
        `${opened ? "the connection to the daemon failed" : "can't reach the daemon"}: ${describeError(error)}`,
      ),
    );
  }

  #startHeartbeats(): void {
    const heartbeat = setInterval(() => this.#send({ type: "heartbeat" }), heartbeatMilliseconds);
    this.#restartSilenceLimit();
    void this.ended.then(() => clearInterval(heartbeat));
  }

  #restartSilenceLimit(): void {
    this.#cancelSilenceLimit();
    this.#cancelSilenceLimit = afterAwake(silenceLimitMilliseconds, () => {
      this.#lose(`heard nothing from the daemon for ${silenceLimitMilliseconds / 1000} seconds`, {
        closeCleanly: false,
      });
    });
  }

  #receive(data: WebSocket.RawData, isBinary: boolean): void {
    if (this.#ending) return;
    this.#restartSilenceLimit();
    let message: DaemonMessage;
    try {
      message = decode(data, isBinary);
    } catch (error) {
      this.#fail(`the daemon sent a malformed message: ${describeError(error)}`, {
        socketCode: closeCode.invalidData,
      });
      return;
    }
    switch (message.type) {
      case "command":
        // A rejection is a bug in the host, so it is left to the process's crash handler.
        void this.#session.handle(message);
        break;
      case "resume":
        this.#session.resume(message.seq, this.#send);
        this.#listener.onResume();
        break;
      case "acknowledgement":
        this.#session.acknowledge(message.seq);
        break;
      case "heartbeat":
        break;
      case "unknown":
        this.#listener.report(`ignored a message of unknown type "${typeName(message.raw)}"`);
        break;
    }
  }

  readonly #send: Send = (message) => {
    if (this.#ending) return;
    const data = JSON.stringify(encodeHostMessage(message));
    // Redialling wouldn't help, because the session would resend the same event.
    if (Buffer.byteLength(data) > maxHostMessageBytes) this.#fail("an event is too long for the daemon");
    else this.#socket.send(data);
  };

  #handleClose(code: number, reason: Buffer): void {
    const explain = (problem: string) => (reason.length > 0 ? `${problem}: ${reason}` : problem);
    if (code === closeCode.normal) this.#end("closed");
    else if (code === unsupportedVersionCloseCode)
      this.#fail(explain(`the daemon refused protocol version ${protocolVersion}`));
    else this.#lose(explain(`the connection to the daemon closed with code ${code}`));
  }

  #fail(problem: string, options?: EndOptions): void {
    this.#endWithProblem("failed", problem, options);
  }

  #lose(problem: string, options?: EndOptions): void {
    this.#endWithProblem("lost", problem, options);
  }

  #endWithProblem(outcome: "failed" | "lost", problem: string, options?: EndOptions): void {
    if (this.#ending) return;
    this.#listener.report(problem);
    this.#end(outcome, options);
  }

  /** Gives an open connection a moment to close cleanly, which a daemon that has gone silent would never do. */
  #end(
    outcome: ConnectionOutcome,
    { socketCode = closeCode.goingAway, closeCleanly = true }: EndOptions = {},
  ): void {
    if (this.#ending) return;
    this.#ending = true;
    this.#cancelSilenceLimit();
    this.#session.detach(this.#send);
    const finish = () => {
      clearTimeout(timeout);
      this.#ended.resolve(outcome);
      this.#socket.terminate();
    };
    const timeout = setTimeout(finish, closeTimeoutMilliseconds);
    if (!closeCleanly || this.#socket.readyState !== WebSocket.OPEN) return finish();
    this.#socket.on("close", finish);
    this.#socket.close(socketCode);
  }
}

/** Throws errors that never quote the message's content. */
function decode(data: WebSocket.RawData, isBinary: boolean): DaemonMessage {
  if (isBinary) throw new DecodingError("", "expected a text frame, got a binary frame");
  let json: JSONValue;
  try {
    json = JSON.parse(data.toString());
  } catch {
    throw new DecodingError("", "invalid JSON");
  }
  return decodeDaemonMessage(json);
}
