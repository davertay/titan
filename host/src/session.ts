import type { Driver } from "./driver.ts";
import type { DaemonMessageCommand, HostEvent, HostMessage } from "./generated/host-protocol.ts";

/** Carries out the daemon's commands with a driver, and reports each one as numbered events. */
export class Session {
  #lastSeq = 0;

  constructor(
    private readonly driver: Driver,
    private readonly send: (message: HostMessage) => void,
  ) {}

  async handle({ id, command }: DaemonMessageCommand): Promise<void> {
    switch (command.type) {
      case "startSession":
        await this.driver.startSession();
        this.#emit(id, { type: "sessionStarted" });
        break;
      case "sendPrompt":
        for await (const event of this.driver.sendPrompt(command.text)) this.#emit(id, event);
        this.#emit(id, { type: "turnEnd", reason: "completed" });
        break;
      case "unknown":
        throw new Error("the daemon sent a command this host doesn't know");
    }
  }

  #emit(commandId: string, event: HostEvent): void {
    this.#lastSeq += 1;
    this.send({ type: "event", seq: this.#lastSeq, commandId, event });
  }
}
