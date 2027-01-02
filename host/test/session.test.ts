import { beforeEach, describe, expect, test } from "bun:test";
import type { Driver, DriverEvent } from "../src/driver.ts";
import type {
  HostCommand,
  HostEvent,
  HostMessage,
  HostMessageEvent,
} from "../src/generated/host-protocol.ts";
import { Session } from "../src/session.ts";

/** Echoes prompts in one delta. Replace a method to make it fail or wait. */
class FakeDriver implements Driver {
  startSession = async (): Promise<void> => {};
  sendPrompt = (text: string): AsyncIterable<DriverEvent> => stream(text);
}

async function* stream(...steps: (string | Error | Promise<void>)[]): AsyncGenerator<DriverEvent> {
  for (const step of steps) {
    if (step instanceof Error) throw step;
    if (step instanceof Promise) await step;
    else yield { type: "textDelta", text: step };
  }
}

const start: HostCommand = { type: "startSession" };
const prompt: HostCommand = { type: "sendPrompt", text: "hi" };

const sessionStarted: HostEvent = { type: "sessionStarted" };
const turnEnd: HostEvent = { type: "turnEnd", reason: "completed" };

let driver: FakeDriver;
let sent: HostMessage[];
let session: Session;

beforeEach(() => {
  driver = new FakeDriver();
  sent = [];
  session = new Session("s1", driver);
  session.resume(0, (message) => sent.push(message));
});

function handle(id: string, command: HostCommand): Promise<void> {
  return session.handle({ type: "command", id, command });
}

function delta(text: string): HostEvent {
  return { type: "textDelta", text };
}

function failure(code: string, message: string): HostEvent {
  return { type: "error", code, message };
}

/** Checks everything sent so far, numbered from 1. */
function expectSent(...events: [commandId: string, event: HostEvent][]): void {
  expect(sent).toEqual(
    events.map(([commandId, event], index) => ({ type: "event", seq: index + 1, commandId, event })),
  );
}

describe("refused commands", () => {
  test("a prompt before the session has started", async () => {
    await handle("c1", prompt);
    await handle("c2", start);
    await handle("c3", prompt);

    expectSent(
      ["c1", failure("invalidCommand", "the session hasn't started")],
      ["c2", sessionStarted],
      ["c3", delta("hi")],
      ["c3", turnEnd],
    );
  });

  test("a second startSession", async () => {
    await handle("c1", start);
    await handle("c2", start);
    await handle("c3", prompt);

    expectSent(
      ["c1", sessionStarted],
      ["c2", failure("invalidCommand", "the session has already started")],
      ["c3", delta("hi")],
      ["c3", turnEnd],
    );
  });

  test("a prompt or startSession while the session is starting", async () => {
    const ready = Promise.withResolvers<void>();
    driver.startSession = () => ready.promise;
    const starting = handle("c1", start);
    await handle("c2", prompt);
    await handle("c3", start);
    ready.resolve();
    await starting;

    expectSent(
      ["c2", failure("invalidCommand", "the session is still starting")],
      ["c3", failure("invalidCommand", "the session is still starting")],
      ["c1", sessionStarted],
    );
  });

  test("a prompt or startSession during a turn, which still finishes", async () => {
    await handle("c1", start);
    const { promise: paused, resolve: resume } = Promise.withResolvers<void>();
    driver.sendPrompt = () => stream("one ", paused, "two");
    const turn = handle("c2", prompt);
    await Bun.sleep(0);
    await handle("c3", prompt);
    await handle("c4", start);
    resume();
    await turn;

    expectSent(
      ["c1", sessionStarted],
      ["c2", delta("one ")],
      ["c3", failure("invalidCommand", "a turn is already running")],
      ["c4", failure("invalidCommand", "the session has already started")],
      ["c2", delta("two")],
      ["c2", turnEnd],
    );
  });

  test("an unknown command type", async () => {
    await handle("c1", { type: "unknown", raw: { type: "steer", text: "private-content" } });
    await handle("c2", start);

    expectSent(["c1", failure("unsupportedCommand", 'unknown command type "steer"')], ["c2", sessionStarted]);
  });
});

describe("changing connections", () => {
  test("a turn carries on without a connection, and the next one gets what the daemon missed, then the rest", async () => {
    const first: HostMessage[] = [];
    const second: HostMessage[] = [];
    const sendFirst = (message: HostMessage) => void first.push(message);
    session.resume(0, sendFirst);
    await handle("c1", start);
    const pauses = [Promise.withResolvers<void>(), Promise.withResolvers<void>()] as const;
    driver.sendPrompt = () => stream("one ", pauses[0].promise, "two ", pauses[1].promise, "three");
    const turn = handle("c2", prompt);
    await Bun.sleep(0);

    session.detach(sendFirst);
    pauses[0].resolve();
    await Bun.sleep(0);
    session.resume(1, (message) => second.push(message));
    expect(second).toEqual([
      { type: "event", seq: 2, commandId: "c2", event: delta("one ") },
      { type: "event", seq: 3, commandId: "c2", event: delta("two ") },
    ]);
    pauses[1].resolve();
    await turn;

    expect(first).toEqual([
      { type: "event", seq: 1, commandId: "c1", event: sessionStarted },
      { type: "event", seq: 2, commandId: "c2", event: delta("one ") },
    ]);
    expect(second.slice(2)).toEqual([
      { type: "event", seq: 4, commandId: "c2", event: delta("three") },
      { type: "event", seq: 5, commandId: "c2", event: turnEnd },
    ]);
    expect(session.unacknowledged).toEqual(second as HostMessageEvent[]);
  });

  test("detaching a replaced connection leaves the new one attached", async () => {
    const replaced = () => {};
    session.resume(0, replaced);
    session.resume(0, (message) => sent.push(message));
    session.detach(replaced);
    await handle("c1", start);

    expectSent(["c1", sessionStarted]);
  });
});

describe("repeated commands", () => {
  test("are ignored during the original command and after it", async () => {
    const ready = Promise.withResolvers<void>();
    driver.startSession = () => ready.promise;
    const starting = handle("c1", start);
    await handle("c1", start);
    ready.resolve();
    await starting;
    await handle("c1", start);

    const paused = Promise.withResolvers<void>();
    driver.sendPrompt = () => stream("one ", paused.promise, "two");
    const turn = handle("c2", prompt);
    await Bun.sleep(0);
    await handle("c2", prompt);
    paused.resolve();
    await turn;
    session.acknowledge(4);
    await handle("c2", prompt);

    expectSent(["c1", sessionStarted], ["c2", delta("one ")], ["c2", delta("two")], ["c2", turnEnd]);
  });

  test("are ignored after a refusal", async () => {
    await handle("c1", prompt);
    await handle("c2", start);
    await handle("c1", prompt);

    expectSent(["c1", failure("invalidCommand", "the session hasn't started")], ["c2", sessionStarted]);
  });
});

describe("unacknowledged events", () => {
  test("are kept until acknowledged, whether or not a connection is attached", async () => {
    await handle("c1", start);
    expect(session.unacknowledged).toEqual([
      { type: "event", seq: 1, commandId: "c1", event: sessionStarted },
    ]);
    const unattached = new Session("s2", driver);
    await unattached.handle({ type: "command", id: "c1", command: start });
    expect(unattached.unacknowledged).toEqual(session.unacknowledged);

    session.acknowledge(1);
    expect(session.unacknowledged).toEqual([]);
  });

  test("an acknowledgement covers every earlier event, and repeating it changes nothing", async () => {
    await handle("c1", start);
    await handle("c2", prompt);
    await handle("c3", prompt);
    for (const seq of [3, 3, 1]) {
      session.acknowledge(seq);
      expect(session.unacknowledged).toEqual([
        { type: "event", seq: 4, commandId: "c3", event: delta("hi") },
        { type: "event", seq: 5, commandId: "c3", event: turnEnd },
      ]);
    }
  });
});

describe("driver failures", () => {
  test("a failed startSession can be tried again", async () => {
    driver.startSession = async () => {
      throw new Error("no agent found");
    };
    await handle("c1", start);
    await handle("c2", prompt);
    driver.startSession = async () => {};
    await handle("c3", start);

    expectSent(
      ["c1", failure("driverFailed", "no agent found")],
      ["c2", failure("invalidCommand", "the session hasn't started")],
      ["c3", sessionStarted],
    );
  });

  test.each<[string, () => AsyncIterable<DriverEvent>, string[]]>([
    [
      "before returning a stream",
      () => {
        throw new Error("the agent stopped");
      },
      [],
    ],
    ["before the first delta", () => stream(new Error("the agent stopped"), "late"), []],
    ["after a delta", () => stream("one ", new Error("the agent stopped"), "late"), ["one "]],
  ])("the next prompt works after a failure %s", async (_, sendPrompt, texts) => {
    await handle("c1", start);
    driver.sendPrompt = sendPrompt;
    await handle("c2", prompt);
    driver.sendPrompt = (text) => stream(text);
    await handle("c3", prompt);

    expectSent(
      ["c1", sessionStarted],
      ...texts.map((text): [string, HostEvent] => ["c2", delta(text)]),
      ["c2", failure("driverFailed", "the agent stopped")],
      ["c3", delta("hi")],
      ["c3", turnEnd],
    );
  });

  test.each<[unknown, string]>([
    [new TypeError(), "TypeError"],
    ["just text", "just text"],
    ["", "unknown error"],
    [undefined, "undefined"],
  ])("gives a readable message when the driver throws %p", async (thrown, message) => {
    driver.startSession = async () => {
      throw thrown;
    };
    await handle("c1", start);

    expectSent(["c1", failure("driverFailed", message)]);
  });
});
