process.on("SIGUSR2", () => {
  throw new TypeError("private-content");
});
await import("../../src/main.ts");
