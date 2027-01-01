import { describeError } from "./describe-error.ts";
import type { Driver } from "./driver.ts";
import type {
  DaemonMessageCommand,
  ErrorCode,
  HostEvent,
  HostMessage,
  HostMessageEvent,
} from "./generated/host-protocol.ts";
import { typeName } from "./json-coding.ts";

type State = "notStarted" | "starting" | "idle" | "runningTurn";

const stillStarting = "the session is still starting";
const alreadyStarted = "the session has already started";

const startRefusals: Record<Exclude<State, "notStarted">, string> = {
  starting: stillStarting,
  idle: alreadyStarted,
  runningTurn: alreadyStarted,
};

const promptRefusals: Record<Exclude<State, "idle">, string> = {
  notStarted: "the session hasn't started",
  starting: stillStarting,
  runningTurn: "a turn is already running",
};

export type Send = (message: HostMessage) => void;

/**
 * Carries out the daemon's commands with a driver, and reports each one as numbered events. It needs no connection to
 * exist or to carry on with a turn. It keeps each event until the daemon has saved it, and resends it on a new connection.
 */
export class Session {
  readonly id: string;
  readonly #driver: Driver;
  #send: Send | undefined;
  #state: State = "notStarted";
  #lastSeq = 0;
  #unacknowledged: HostMessageEvent[] = [];
  readonly #receivedCommandIds = new Set<string>();

  constructor(id: string, driver: Driver) {
    this.id = id;
    this.#driver = driver;
  }

  /** Every event the daemon hasn't said it saved, oldest first. */
  get unacknowledged(): readonly HostMessageEvent[] {
    return this.#unacknowledged;
  }

  /** Discards every event up to and including this `seq`. */
  acknowledge(seq: number): void {
    this.#unacknowledged = this.#unacknowledged.filter((event) => event.seq > seq);
  }

  /**
   * Sends every event after this `seq`, and then each new one, to this connection instead of any earlier one. The daemon
   * has the events up to and including `seq`, so they are discarded.
   */
  resume(seq: number, send: Send): void {
    this.acknowledge(seq);
    this.#send = send;
    for (const event of this.#unacknowledged) send(event);
  }

  /** Does nothing if another connection has replaced this one. */
  detach(send: Send): void {
    if (this.#send === send) this.#send = undefined;
  }

  /** Ignores a command it has received before, because the original's events are resent if the daemon needs them. */
  async handle({ id, command }: DaemonMessageCommand): Promise<void> {
    if (this.#receivedCommandIds.has(id)) return;
    this.#receivedCommandIds.add(id);
    switch (command.type) {
      case "startSession":
        return this.#startSession(id);
      case "sendPrompt":
        return this.#sendPrompt(id, command.text);
      case "unknown":
        return this.#emitError(id, "unsupportedCommand", `unknown command type "${typeName(command.raw)}"`);
    }
  }

  async #startSession(id: string): Promise<void> {
    if (this.#state !== "notStarted")
      return this.#emitError(id, "invalidCommand", startRefusals[this.#state]);
    this.#state = "starting";
    try {
      await this.#driver.startSession();
    } catch (error) {
      this.#state = "notStarted";
      return this.#emitError(id, "driverFailed", describeError(error));
    }
    this.#state = "idle";
    this.#emit(id, { type: "sessionStarted" });
  }

  async #sendPrompt(id: string, text: string): Promise<void> {
    if (this.#state !== "idle") return this.#emitError(id, "invalidCommand", promptRefusals[this.#state]);
    this.#state = "runningTurn";
    try {
      for await (const event of this.#driver.sendPrompt(text)) this.#emit(id, event);
    } catch (error) {
      this.#state = "idle";
      return this.#emitError(id, "driverFailed", describeError(error));
    }
    this.#state = "idle";
    this.#emit(id, { type: "turnEnd", reason: "completed" });
  }

  #emitError(commandId: string, code: ErrorCode, message: string): void {
    this.#emit(commandId, { type: "error", code, message });
  }

  #emit(commandId: string, event: HostEvent): void {
    this.#lastSeq += 1;
    const message: HostMessageEvent = { type: "event", seq: this.#lastSeq, commandId, event };
    this.#unacknowledged.push(message);
    this.#send?.(message);
  }
}
