# Daemon

`titand` serves WebSockets with routes `/client` for clients and `/host` for hosts. `titanctl` is a small utility for talking to `titand`. Both are thin executables, the code lives in the SPMs.

From the repo root, `make run-daemon` compiles the host and runs `titand` with it and `--generate-token`. It listens on `TITAN_PORT`, default 8482. Then, from this folder in another terminal:

```bash
swift run titanctl status
swift run titanctl prompt "hi"     # Add --session <id> to continue a session
```

`TITAN_CLIENT_TOKEN` sets the token for both programs and takes priority. Without it, `--generate-token` keeps a token in `~/Library/Application Support/Titan/client-token`, and clients read it from there. With neither, `titand` refuses to start.

`TITAN_HOST_EXECUTABLE` is the path of the compiled host. Without it, `titand` looks for `harness-host` next to its own binary. If there is no usable host, it logs a warning and refuses to start sessions, but still runs.

`TITAN_DATABASE` is the path of the SQLite database, default `~/Library/Application Support/Titan/daemon.sqlite`. Only one daemon can use a file at a time, so to run a development daemon beside the real one, set both `TITAN_DATABASE` and `TITAN_PORT`.

If `titand` crashes, its hosts keep working and redial. Start it again with the same port and database, and it carries on with their sessions. Each host has 5 minutes from startup to return. They aren't the new daemon's child processes, so it gets neither their stderr nor notice of their exit, and a client can't rejoin a turn that was running.

Tests must never open the real database: pass a `DaemonDatabase` in a temporary folder, or set `TITAN_DATABASE` or `CFFIXED_USER_HOME` for a child process.

`DaemonStore` must not import Hummingbird.

The database holds only a hash of each live session's host token, never the token.

Hosts get the daemon's environment without any `TITAN_` variable, plus their own `TITAN_HOST_TOKEN`.

## Log

`titand` logs to stderr and the unified log, which cuts entries off after about 1 KB. Use the full path, because `log` is a builtin in zsh:

```bash
/usr/bin/log show --last 10m --predicate 'subsystem == "com.handinclaw.titan.daemon"'
```

Log to `Logger.current` for the session ID. Detached tasks don't inherit it, so pass them a logger.

To expect a diagnostic in a test, put `withKnownIssue` around the whole daemon: its tasks don't see a block that starts after they do.
