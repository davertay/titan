/** Never returns an empty string. */
export function describeError(error: unknown): string {
  const description = error instanceof Error ? error.message || error.name : String(error);
  return description.trim() || "unknown error";
}
