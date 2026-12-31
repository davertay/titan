# Harness Host

`harness-host` runs one agent session. It dials out to the daemon, registers, takes commands and streams events back. It contains no workflow logic, and exits when its connection closes.

From the repo root:

```bash
make host
TITAN_HOST_TOKEN=… host/dist/harness-host --daemon ws://127.0.0.1:8482/host --session s1 --driver echo
```

It prints nothing to stdout. Stderr gets one line per problem, which the daemon copies to its log, and must never contain the token or a message's content:

- **Diagnostics**, from `reportIssue(message, severity)`: a programming error, or a state the host can't continue from. The line has the severity and the caller's location, such as `harness-host: error at src/session.ts:42: …`. Once the host is registered, the daemon gets the diagnostic as a message too, without waiting for delivery. Call it as a statement, never as `return reportIssue(…)` or `() => reportIssue(…)`, or the location can be wrong.
- **Crashes**, from an uncaught exception or an unhandled rejection, including an unexpected error while handling a command. They are diagnostics too, but give only the error's type and where it was thrown, because its message could quote a prompt. The host then closes its connection and exits with code 1.
- **Other problems**, from `writeProblem`: bad launch settings, not reaching the daemon, or a malformed or unknown message from it. A failed driver isn't written here. It becomes an `error` event.

An unexpected diagnostic fails the test that causes it. To expect one, call `expectDiagnostics` from `test/diagnostics.ts` after causing it. For the compiled host, `StubDaemon` does the same with the diagnostics it receives: call its own `expectDiagnostics`.

The `faulty` driver reports a diagnostic for each prompt and then completes the turn. A prompt starting with `throw` or `reject` crashes the host instead. The driver is only for tests, so the usage text leaves it out.

The host removes the token from `process.env`, but `Bun.spawn` ignores that by default. Pass `env: process.env` when starting any child process, or it inherits the token.

The token rules in the root `AGENTS.md` apply here.
