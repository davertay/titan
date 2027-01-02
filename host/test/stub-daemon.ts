import type { ServerWebSocket } from "bun";
import { expect } from "bun:test";
import {
  decodeHostMessage,
  encodeDaemonMessage,
  type HostCommand,
  type HostMessage,
  type HostMessageDiagnostic,
  maxHostMessageBytes,
} from "../src/generated/host-protocol.ts";

/**
 * Stands in for the daemon. It talks to the newest connection and records what hosts send, keeping
 * diagnostics and heartbeats apart. It sends heartbeats only when told to.
 */
export class StubDaemon {
  /** The path and `Authorization` header of each connection attempt. */
  readonly requests: { path: string; authorization: string | null }[] = [];

  /** Answers connection attempts with this HTTP status instead of accepting them. */
  refuseWith: number | undefined;

  /** The `seq` to answer each `register` with, or undefined to send no answer. */
  resumeFrom: number | undefined = 0;

  /** The code each closed connection ended with. */
  readonly closeCodes: number[] = [];

  /** How many heartbeats hosts have sent. */
  heartbeatCount = 0;

  #pong = () => {};
  #socket: ServerWebSocket | undefined;
  readonly #received: HostMessage[] = [];
  readonly #diagnostics: HostMessageDiagnostic[] = [];
  #wake = () => {};

  readonly #server = Bun.serve({
    hostname: "127.0.0.1",
    port: 0,
    fetch: (request, server) => {
      this.requests.push({
        path: new URL(request.url).pathname,
        authorization: request.headers.get("Authorization"),
      });
      if (this.refuseWith) return new Response("Refused", { status: this.refuseWith });
      if (server.upgrade(request)) return;
      return new Response("Expected a WebSocket", { status: 400 });
    },
    websocket: {
      maxPayloadLength: maxHostMessageBytes,
      open: (socket) => {
        this.#socket = socket;
      },
      message: (_, data) => {
        const message = decodeHostMessage(JSON.parse(data.toString()));
        if (message.type === "diagnostic") this.#diagnostics.push(message);
        else if (message.type === "heartbeat") this.heartbeatCount += 1;
        else this.#received.push(message);
        if (message.type === "register" && this.resumeFrom !== undefined) this.resume(this.resumeFrom);
        this.#wake();
      },
      pong: () => this.#pong(),
      close: (_, code) => {
        this.closeCodes.push(code);
      },
    },
  });

  get url(): string {
    return `ws://127.0.0.1:${this.#server.port}/host`;
  }

  /** How many messages `next` hasn't returned yet. */
  get receivedCount(): number {
    return this.#received.length;
  }

  get diagnosticCount(): number {
    return this.#diagnostics.length;
  }

  async next(): Promise<HostMessage> {
    for (;;) {
      const message = this.#received.shift();
      if (message) return message;
      await new Promise<void>((resolve) => {
        this.#wake = resolve;
      });
    }
  }

  /** Text goes out as a text frame, and bytes as a binary frame. */
  sendRaw(data: string | Uint8Array): void {
    this.#connected.send(data);
  }

  send(id: string, command: HostCommand): void {
    this.sendRaw(JSON.stringify(encodeDaemonMessage({ type: "command", id, command })));
  }

  resume(seq: number): void {
    this.sendRaw(JSON.stringify(encodeDaemonMessage({ type: "resume", seq })));
  }

  acknowledge(seq: number): void {
    this.sendRaw(JSON.stringify(encodeDaemonMessage({ type: "acknowledgement", seq })));
  }

  heartbeat(): void {
    this.sendRaw(JSON.stringify(encodeDaemonMessage({ type: "heartbeat" })));
  }

  /** Waits until the host has read everything sent so far, and everything it sent before that has arrived. */
  async ping(): Promise<void> {
    const { promise, resolve } = Promise.withResolvers<void>();
    this.#pong = resolve;
    this.#connected.ping();
    await promise;
  }

  /** Sends a command and returns every message up to and including its final event. */
  async run(id: string, command: HostCommand): Promise<HostMessage[]> {
    this.send(id, command);
    const messages: HostMessage[] = [];
    for (;;) {
      const message = await this.next();
      messages.push(message);
      if (message.type === "event" && message.event.type !== "textDelta") return messages;
    }
  }

  close(code: number, reason?: string): void {
    this.#connected.close(code, reason);
  }

  /** Drops the connection without a closing handshake. */
  drop(): void {
    this.#connected.terminate();
  }

  /** Checks every diagnostic received since the last call. Any the test doesn't check make `stop` throw. */
  expectDiagnostics(...expected: Omit<HostMessageDiagnostic, "type">[]): void {
    expect(this.#diagnostics.splice(0)).toEqual(
      expected.map((diagnostic) => ({ type: "diagnostic", ...diagnostic })),
    );
  }

  async stop(): Promise<void> {
    await this.#server.stop(true);
    const unexpected = this.#diagnostics.splice(0);
    if (unexpected.length > 0) throw new Error(`Unexpected diagnostics: ${JSON.stringify(unexpected)}`);
  }

  get #connected(): ServerWebSocket {
    if (!this.#socket) throw new Error("No host has connected");
    return this.#socket;
  }
}
