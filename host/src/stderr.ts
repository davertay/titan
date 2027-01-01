/** Writes one line. */
export function writeProblem(problem: string): void {
  console.error(`harness-host: ${problem.replace(/[\s\p{Cc}]+/gu, " ").trim()}`);
}
