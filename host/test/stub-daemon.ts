import type { ServerWebSocket } from "bun";
import {
  decodeHostMessage,
  encodeDaemonMessage,
  type HostCommand,
  type HostMessage,
} from "../src/generated/host-protocol.ts";

/** Stands in for the daemon. It accepts one host and records what the host sends. */
export class StubDaemon {
  /** The path and `Authorization` header of each connection attempt. */
  readonly requests: { path: string; authorization: string | null }[] = [];

  /** Answers connection attempts with this HTTP status instead of accepting them. */
  refuseWith: number | undefined;

  /** The code each closed connection ended with. */
  readonly closeCodes: number[] = [];

  #socket: ServerWebSocket | undefined;
  readonly #received: HostMessage[] = [];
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
      open: (socket) => {
        this.#socket = socket;
      },
      message: (_, data) => {
        this.#received.push(decodeHostMessage(JSON.parse(data.toString())));
        this.#wake();
      },
      close: (_, code) => {
        this.closeCodes.push(code);
      },
    },
  });

  get url(): string {
    return `ws://127.0.0.1:${this.#server.port}/host`;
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

  async stop(): Promise<void> {
    await this.#server.stop(true);
  }

  get #connected(): ServerWebSocket {
    if (!this.#socket) throw new Error("No host has connected");
    return this.#socket;
  }
}
