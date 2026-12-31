# Harness Host

`harness-host` runs one agent session. It dials out to the daemon, registers, takes commands and streams events back. It contains no workflow logic, and exits when its connection closes.

From the repo root:

```bash
make host
TITAN_HOST_TOKEN=… host/dist/harness-host --daemon ws://127.0.0.1:8482/host --session s1 --driver echo
```

It prints nothing to stdout. Stderr gets errors and must never contain the token or a message's content.

The host removes the token from `process.env`, but `Bun.spawn` ignores that by default. Pass `env: process.env` when starting any child process, or it inherits the token.

The token rules in the root `AGENTS.md` apply here.
