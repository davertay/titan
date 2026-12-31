import type { HostEventTextDelta } from "./generated/host-protocol.ts";

export type DriverEvent = HostEventTextDelta;

/** Runs one agent session. The host numbers the events and ends each command, so a driver does neither. */
export interface Driver {
  /** Finishes when the session is ready, or throws. */
  startSession(): Promise<void>;
  /** Finishing the iteration completes the turn, and throwing fails it. */
  sendPrompt(text: string): AsyncIterable<DriverEvent>;
}
