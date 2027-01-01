# Harness Host

`harness-host` runs one agent session. It dials out to the daemon, registers, takes commands and streams events back. It contains no workflow logic.

The session outlives its connections: the host redials after a drop and resends what the daemon hasn't saved. It exits when the daemon ends the session or refuses it, or after 5 minutes awake without a connection. `protocol/README.md` has the rules.

From the repo root:

```bash
make host
TITAN_HOST_TOKEN=… host/dist/harness-host --daemon ws://127.0.0.1:8482/host --session s1 --driver echo
```

It prints nothing to stdout. Stderr gets errors and must never contain the token or a message's content, so uncaught errors are reported without their message.

Call `reportIssue` as a statement, never as `return reportIssue(…)` or `() => reportIssue(…)`, or the location can be wrong. To expect a diagnostic in a test, call `expectDiagnostics` from `test/diagnostics.ts` after causing it, or `StubDaemon`'s own for the compiled host.

The host removes the token from `process.env`, but `Bun.spawn` ignores that by default. Pass `env: process.env` when starting any child process, or it inherits the token.

The token rules in the root `AGENTS.md` apply here.
