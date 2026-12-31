# Daemon

`titand` serves WebSockets with routes `/client` for clients and `/host` for hosts. `titanctl` is a small utility for talking to `titand`. Both are thin executables, the code lives in the SPMs.

From the repo root, `make run-daemon` compiles the host and runs `titand` with it and `--generate-token`. It listens on `TITAN_PORT`, default 8482. Then, from this folder in another terminal:

```bash
swift run titanctl status
swift run titanctl prompt "hi"     # Add --session <id> to continue a session
```

`TITAN_CLIENT_TOKEN` sets the token for both programs and takes priority. Without it, `--generate-token` keeps a token in `~/Library/Application Support/Titan/client-token`, and clients read it from there. With neither, `titand` refuses to start.

`TITAN_HOST_EXECUTABLE` is the path of the compiled host. Without it, `titand` looks for `harness-host` next to its own binary. If there is no usable host, it logs a warning and refuses to start sessions, but still runs.

Hosts get the daemon's environment without any `TITAN_` variable, plus their own `TITAN_HOST_TOKEN`.

## Log

`titand` logs to stderr and the unified log, which cuts entries off after about 1 KB. Use the full path, because `log` is a builtin in zsh:

```bash
/usr/bin/log show --last 10m --predicate 'subsystem == "com.handinclaw.titan.daemon"'
```

Log to `Logger.current` for the session ID. Detached tasks don't inherit it, so pass them a logger.

To expect a diagnostic in a test, put `withKnownIssue` around the whole daemon: its tasks don't see a block that starts after they do.
