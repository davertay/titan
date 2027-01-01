// Built into Bun, so not in package.json. The global WebSocket has no event giving a refused connection's HTTP status.
import WebSocket from "ws";
import { describeError } from "./describe-error.ts";
import {
  type DaemonMessage,
  decodeDaemonMessage,
  encodeHostMessage,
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

/** JSON takes at most 6 bytes for each UTF-16 unit, so this stays within the daemon's limit of 64 KB per message. */
const maxDiagnosticLength = 8192;

const closeCode = { normal: 1000, goingAway: 1001, invalidData: 1007 };

export type Outcome = "closed" | "failed";

/** Connects to the daemon, registers, and is attached to a session until either side ends the connection. */
export class DaemonConnection {
  readonly #ended = Promise.withResolvers<Outcome>();
  readonly #socket: WebSocket;
  readonly #session: Session;
  readonly #token: string;
  readonly #report: (problem: string) => void;
  #registered = false;
  /** Set once, when the connection starts to end. After that, only `abort` changes the outcome. */
  #ending: { outcome: Outcome } | undefined;

  /** `report` gets each problem as it happens, including the one behind a "failed" outcome. */
  constructor(
    { daemon, token }: Pick<LaunchSettings, "daemon" | "token">,
    session: Session,
    report: (problem: string) => void,
  ) {
    this.#session = session;
    this.#token = token;
    this.#report = report;
    this.#socket = new WebSocket(daemon, { headers: { Authorization: `Bearer ${token}` } });
    this.#watchConnecting();
    this.#socket.on("message", (data, isBinary) => this.#receive(data, isBinary));
    this.#socket.on("close", (code, reason) => this.#handleClose(code, reason));
  }

  /** The process should exit once this resolves: a socket that never opened or won't close is left as it is. */
  get ended(): Promise<Outcome> {
    return this.#ended.promise;
  }

  close(): void {
    this.#end("closed");
  }

  /** Closes the connection as failed, even if it was already closing. The caller reports why. */
  abort(): void {
    if (this.#ending) this.#ending.outcome = "failed";
    else this.#end("failed");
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
        this.#fail(`can't reach the daemon: no answer within ${connectTimeoutMilliseconds / 1000} seconds`),
      connectTimeoutMilliseconds,
    );
    this.#socket.on("open", () => {
      opened = true;
      clearTimeout(timeout);
      this.#send({ type: "register", protocolVersion, sessionId: this.#session.id });
      this.#registered = true;
      this.#session.attach(this.#send);
    });
    this.#socket.on("unexpected-response", (_, { statusCode }) =>
      this.#fail(
        statusCode === 401
          ? "the daemon refused the token (HTTP status 401)"
          : `the daemon answered with unexpected HTTP status ${statusCode}`,
      ),
    );
    this.#socket.on("error", (error) =>
      this.#fail(
        `${opened ? "the connection to the daemon failed" : "can't reach the daemon"}: ${describeError(error)}`,
      ),
    );
  }

  #receive(data: WebSocket.RawData, isBinary: boolean): void {
    if (this.#ending) return;
    let message: DaemonMessage;
    try {
      message = decode(data, isBinary);
    } catch (error) {
      this.#fail(`the daemon sent a malformed message: ${describeError(error)}`, closeCode.invalidData);
      return;
    }
    switch (message.type) {
      case "command":
        // A rejection is a bug in the host, so it is left to the process's crash handler.
        void this.#session.handle(message);
        break;
      case "acknowledgement":
        this.#session.acknowledge(message.seq);
        break;
      case "unknown":
        this.#report(`ignored a message of unknown type "${typeName(message.raw)}"`);
        break;
    }
  }

  readonly #send: Send = (message) => {
    if (!this.#ending) this.#socket.send(JSON.stringify(encodeHostMessage(message)));
  };

  #handleClose(code: number, reason: Buffer): void {
    if (code === closeCode.normal || code === closeCode.goingAway) return this.#end("closed");
    const problem =
      code === unsupportedVersionCloseCode
        ? `the daemon refused protocol version ${protocolVersion}`
        : `the connection to the daemon closed with code ${code}`;
    this.#fail(reason.length > 0 ? `${problem}: ${reason}` : problem);
  }

  #fail(problem: string, socketCode?: number): void {
    if (!this.#ending) this.#report(problem);
    this.#end("failed", socketCode);
  }

  /** Gives an open connection a moment to close cleanly. */
  #end(outcome: Outcome, socketCode = closeCode.goingAway): void {
    if (this.#ending) return;
    const ending = { outcome };
    this.#ending = ending;
    this.#session.detach(this.#send);
    const finish = () => this.#ended.resolve(ending.outcome);
    if (this.#socket.readyState !== WebSocket.OPEN) return finish();
    this.#socket.on("close", finish);
    setTimeout(finish, closeTimeoutMilliseconds);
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
