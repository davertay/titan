# Daemon

`titand` serves WebSockets with routes `/client` for clients and `/host` for hosts. `titanctl` is a small utility for talking to `titand`. Both are thin executables, the code lives in the SPMs.

From the repo root, `make run-daemon` compiles the host and runs `titand` with it and `--generate-token`. It listens on `TITAN_PORT`, default 8482. Then, from this folder in another terminal:

```bash
swift run titanctl status
swift run titanctl prompt "hi"     # Add --session <id> to continue a session
```

`TITAN_CLIENT_TOKEN` sets the token for both programs and takes priority. Without it, `--generate-token` keeps a token in `~/Library/Application Support/Titan/client-token`, and clients read it from there. With neither, `titand` refuses to start.

`TITAN_HOST_EXECUTABLE` is the path of the compiled host. Without it, `titand` looks for `harness-host` next to its own binary. If there is no usable host, it logs a warning and refuses to start sessions, but still runs.

`titand` keeps its state in a SQLite database, `~/Library/Application Support/Titan/daemon.sqlite`. `TITAN_DATABASE` sets a different path. Only one daemon can use a file at a time, so to run a development daemon beside the real one, set both `TITAN_DATABASE` and `TITAN_PORT`. If `titand` can't use the file, it refuses to start and leaves the file as it is.

The database code is in `DaemonStore`, which must not import Hummingbird. In tests, pass a `DaemonDatabase` in a temporary folder, or set `TITAN_DATABASE` or `CFFIXED_USER_HOME` for a child process.

A feature changes state by appending events with `EventLog`. Each is a `DaemonEvent`, a protocol in `core/`'s `DaemonEvents`, and is listed in `Daemon.eventTypes`. The tables are the durable state. Never read old events to work out the current state, because they get deleted.

A client's request to change state is a `DaemonCommand`, also in `DaemonEvents`. Its `CommandHandler` is listed in `Daemon.commandHandlers`. `CommandRunner` runs each command ID once: a result or a `CommandRefusal` is saved and returned to a retry, and any other error saves nothing. Handlers run inside the transaction, so start slow work with `afterCommit`. `startSession` and `sendPrompt` don't use this yet.

A client sends a feature's command with its name as the `type` and its JSON as the `content`, and gets the result back in `commandAccepted`:

```json
{"type":"command","id":"c1","command":{"type":"note.add","content":{"text":"hi"}}}
{"type":"reply","id":"c1","result":{"type":"commandAccepted","content":{"id":1}}}
```

A refusal reaches the client with its own code and message, so never put internal details in one. Any other error is logged, and the client gets only `commandFailed`.

Hosts get the daemon's environment without any `TITAN_` variable, plus their own `TITAN_HOST_TOKEN`.

## Log

`titand` logs to stderr and the unified log, which cuts entries off after about 1 KB. Use the full path, because `log` is a builtin in zsh:

```bash
/usr/bin/log show --last 10m --predicate 'subsystem == "com.handinclaw.titan.daemon"'
```

Log to `Logger.current` for the session ID. Detached tasks don't inherit it, so pass them a logger.

To expect a diagnostic in a test, put `withKnownIssue` around the whole daemon: its tasks don't see a block that starts after they do.
