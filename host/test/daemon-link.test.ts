import { afterEach, beforeEach, expect, jest, test } from "bun:test";
import type { ConnectionListener, ConnectionOutcome } from "../src/daemon-connection.ts";
import { type Connection, DaemonLink } from "../src/daemon-link.ts";

/** Ends when the test says so, or as soon as it is closed. */
class FakeConnection implements Connection {
  readonly #ended = Promise.withResolvers<ConnectionOutcome>();
  readonly ended = this.#ended.promise;
  readonly startedAt = Date.now();

  constructor(readonly listener: ConnectionListener) {}

  close(): void {
    this.#ended.resolve("closed");
  }

  sendDiagnostic(): void {}

  end(outcome: ConnectionOutcome, problem?: string): void {
    if (problem) this.listener.report(problem);
    this.#ended.resolve(outcome);
  }
}

const second = 1000;
const minute = 60 * second;
const gaveUp = "gave up after 5 minutes without a connection to the daemon";

let connections: FakeConnection[];
let problems: string[];
let link: DaemonLink;
let outcome: string | undefined;

beforeEach(() => {
  jest.useFakeTimers();
  connections = [];
  problems = [];
  outcome = undefined;
  link = new DaemonLink(
    (listener) => {
      const connection = new FakeConnection(listener);
      connections.push(connection);
      return connection;
    },
    (problem) => problems.push(problem),
  );
  void link.ended.then((ended) => (outcome = ended));
});

afterEach(() => {
  link.abort();
  jest.useRealTimers();
});

function latest(): FakeConnection {
  const connection = connections.at(-1);
  if (!connection) throw new Error("Never connected");
  return connection;
}

/** Lets promise callbacks run. */
async function settle(): Promise<void> {
  for (let turn = 0; turn < 20; turn += 1) await Promise.resolve();
}

async function advance(milliseconds: number): Promise<void> {
  jest.advanceTimersByTime(milliseconds);
  await settle();
}

async function lose(problem?: string): Promise<void> {
  latest().end("lost", problem);
  await settle();
}

/** Loses the latest connection, and returns how long the link waits before the next one. */
async function delayAfterLoss(): Promise<number> {
  const count = connections.length;
  await lose();
  const lostAt = Date.now();
  while (connections.length === count) await advance(50);
  return latest().startedAt - lostAt;
}

test("retries quickly at first, backs off to every 10 seconds, and starts again after a reconnect", async () => {
  const delays: number[] = [];
  for (let attempt = 0; attempt < 9; attempt += 1) delays.push(await delayAfterLoss());
  expect(delays).toEqual([100, 200, 400, 800, 1600, 3200, 6400, 10_000, 10_000]);

  latest().listener.onResume();
  expect(await delayAfterLoss()).toBe(100);
});

test("gives up after 5 minutes of failed attempts", async () => {
  const start = Date.now();
  while (Date.now() - start < 5 * minute - 50) {
    await lose("can't reach the daemon");
    await advance(50);
  }
  expect(outcome).toBeUndefined();
  await advance(50);

  expect(outcome).toBe("failed");
  expect(problems).toEqual(["can't reach the daemon", gaveUp]);
});

test("gives up on a connection that the daemon never accepts", async () => {
  await advance(5 * minute - 1);
  expect(outcome).toBeUndefined();
  await advance(1);

  expect(outcome).toBe("failed");
  expect(connections.length).toBe(1);
});

test("a reconnect resets the limit, and a live connection has none", async () => {
  await advance(4 * minute);
  latest().listener.onResume();
  await advance(60 * minute);
  expect(outcome).toBeUndefined();

  await lose();
  await advance(5 * minute - 1);
  expect(outcome).toBeUndefined();
  await advance(1);
  expect(outcome).toBe("failed");
});

test("reports a repeated problem again only after a reconnect", async () => {
  await lose("refused");
  await advance(10 * second);
  await lose("refused");
  await advance(10 * second);
  await lose("timed out");
  await advance(10 * second);
  latest().listener.onResume();
  await lose("dropped");
  await advance(10 * second);
  await lose("refused");

  expect(problems).toEqual(["refused", "timed out", "dropped", "refused"]);
});

test.each(["closed", "failed"] as const)("doesn't redial a connection that ended as %s", async (ended) => {
  latest().end(ended);
  await settle();

  expect(outcome).toBe(ended);
  await advance(minute);
  expect(connections.length).toBe(1);
});

test("closing stops at once while waiting to redial", async () => {
  await lose();
  link.close();
  await settle();

  expect(outcome).toBe("closed");
  await advance(minute);
  expect(connections.length).toBe(1);
});

test("aborting fails a link that is already closing", async () => {
  link.close();
  link.abort();
  await settle();

  expect(outcome).toBe("failed");
  expect(problems).toEqual([]);
});
