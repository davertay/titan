const stepMilliseconds = 1000;

/**
 * Runs `action` after this much time awake, and returns a function that cancels it. A timer can count time the Mac
 * spends asleep, so this counts short ones, and each sleep adds at most one step.
 */
export function afterAwake(milliseconds: number, action: () => void): () => void {
  let remaining = milliseconds;
  let timer: ReturnType<typeof setTimeout>;
  const wait = () => {
    const step = Math.min(stepMilliseconds, remaining);
    timer = setTimeout(() => {
      remaining -= step;
      if (remaining > 0) wait();
      else action();
    }, step);
  };
  wait();
  return () => clearTimeout(timer);
}
