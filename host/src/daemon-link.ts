import { afterAwake } from "./awake-timer.ts";
import type { ConnectionListener, ConnectionOutcome } from "./daemon-connection.ts";
import { reconnectLimitMinutes } from "./generated/host-protocol.ts";
import type { Diagnostic } from "./report-issue.ts";

const firstDelayMilliseconds = 100;
const maxDelayMilliseconds = 10_000;

export type LinkOutcome = Exclude<ConnectionOutcome, "lost">;

export interface Connection {
  readonly ended: Promise<ConnectionOutcome>;
  close(): void;
  sendDiagnostic(diagnostic: Diagnostic): void;
}

/** Keeps the host connected to the daemon, dialling again after each lost connection until the limit without one. */
export class DaemonLink {
  readonly #connect: (listener: ConnectionListener) => Connection;
  readonly #report: (problem: string) => void;
  readonly #stop = Promise.withResolvers<void>();
  #connection: Connection | undefined;
  /** Set once the host's own side wants to stop. */
  #stopped: LinkOutcome | undefined;
  #delay = firstDelayMilliseconds;
  /** Set unless the daemon has accepted the connection. */
  #cancelLimit: (() => void) | undefined;
  #lastProblem: string | undefined;
  /** Resolves once the host should exit. */
  readonly ended: Promise<LinkOutcome>;

  constructor(connect: (listener: ConnectionListener) => Connection, report: (problem: string) => void) {
    this.#connect = connect;
    this.#report = report;
    this.ended = this.#run();
  }

  close(): void {
    this.#stopAs("closed");
  }

  /** Ends the link as failed, even if it was already closing. The caller reports why. */
  abort(): void {
    this.#stopAs("failed");
  }

  /** Does nothing while disconnected. */
  sendDiagnostic(diagnostic: Diagnostic): void {
    this.#connection?.sendDiagnostic(diagnostic);
  }

  async #run(): Promise<LinkOutcome> {
    this.#startLimit();
    try {
      for (;;) {
        this.#connection = this.#connect({
          report: (problem) => this.#reportOnce(problem),
          onResume: () => this.#handleResume(),
        });
        const outcome = await this.#connection.ended;
        if (this.#stopped === "failed") return "failed";
        if (outcome !== "lost") return outcome;
        this.#startLimit();
        await this.#waitToRedial();
        if (this.#stopped) return this.#stopped;
      }
    } finally {
      this.#cancelLimit?.();
    }
  }

  #stopAs(outcome: LinkOutcome): void {
    if (this.#stopped !== "failed") this.#stopped = outcome;
    this.#stop.resolve();
    this.#connection?.close();
  }

  #handleResume(): void {
    this.#cancelLimit?.();
    this.#cancelLimit = undefined;
    this.#delay = firstDelayMilliseconds;
    this.#lastProblem = undefined;
  }

  /** Does nothing if the limit is already running. */
  #startLimit(): void {
    this.#cancelLimit ??= afterAwake(reconnectLimitMinutes * 60_000, () => {
      this.#report(`gave up after ${reconnectLimitMinutes} minutes without a connection to the daemon`);
      this.abort();
    });
  }

  async #waitToRedial(): Promise<void> {
    if (this.#stopped) return;
    const { promise, resolve } = Promise.withResolvers<void>();
    const timer = setTimeout(resolve, this.#delay);
    this.#delay = Math.min(this.#delay * 2, maxDelayMilliseconds);
    await Promise.race([promise, this.#stop.promise]);
    clearTimeout(timer);
  }

  /** Every attempt usually fails in the same way, so this skips repeats until the daemon accepts a connection. */
  #reportOnce(problem: string): void {
    if (problem === this.#lastProblem) return;
    if (this.#cancelLimit) this.#lastProblem = problem;
    this.#report(problem);
  }
}
