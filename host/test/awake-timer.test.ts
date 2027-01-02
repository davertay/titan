import { afterEach, beforeEach, expect, jest, test } from "bun:test";
import { afterAwake } from "../src/awake-timer.ts";

beforeEach(() => void jest.useFakeTimers());
afterEach(() => void jest.useRealTimers());

test("runs the action once, after exactly the time given", () => {
  const action = jest.fn();
  afterAwake(2500, action);
  jest.advanceTimersByTime(2499);
  expect(action).not.toHaveBeenCalled();
  jest.advanceTimersByTime(1);
  expect(action).toHaveBeenCalledTimes(1);
  jest.advanceTimersByTime(10_000);
  expect(action).toHaveBeenCalledTimes(1);
});

test("never sets a timer longer than a second, which is the most that one sleep can count for", () => {
  const delays: unknown[] = [];
  const setTimer = jest.spyOn(globalThis, "setTimeout");
  afterAwake(5000, () => {});
  jest.advanceTimersByTime(5000);
  delays.push(...setTimer.mock.calls.map(([, delay]) => delay));
  setTimer.mockRestore();

  expect(delays).toEqual([1000, 1000, 1000, 1000, 1000]);
});

test("does nothing once cancelled", () => {
  const action = jest.fn();
  const cancel = afterAwake(3000, action);
  jest.advanceTimersByTime(1500);
  cancel();
  jest.advanceTimersByTime(10_000);
  expect(action).not.toHaveBeenCalled();
});
