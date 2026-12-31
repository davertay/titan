import { describeError } from "./describe-error.ts";
import type { Driver } from "./driver.ts";
import type { DaemonMessageCommand, ErrorCode, HostEvent, HostMessage } from "./generated/host-protocol.ts";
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

/** Carries out the daemon's commands with a driver, and reports each one as numbered events. */
export class Session {
  readonly #driver: Driver;
  readonly #send: (message: HostMessage) => void;
  #state: State = "notStarted";
  #lastSeq = 0;

  constructor(driver: Driver, send: (message: HostMessage) => void) {
    this.#driver = driver;
    this.#send = send;
  }

  async handle({ id, command }: DaemonMessageCommand): Promise<void> {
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
    this.#send({ type: "event", seq: this.#lastSeq, commandId, event });
  }
}
