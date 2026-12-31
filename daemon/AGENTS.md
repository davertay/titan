# Daemon

`titand` serves WebSockets with routes `/client` for clients and `/host` for hosts. `titanctl` is a small utility for talking to `titand`. Both are thin executables, the code lives in the SPMs.

From the repo root, `make run-daemon` compiles the host and runs `titand` with it and `--generate-token`. It listens on `TITAN_PORT`, default 8482. Then, from this folder in another terminal:

```bash
swift run titanctl status
swift run titanctl prompt "hi"     # Add --session <id> to continue a session
```

`TITAN_CLIENT_TOKEN` sets the token for both programs and takes priority. Without it, `--generate-token` keeps a token in `~/Library/Application Support/Titan/client-token`, and clients read it from there. With neither, `titand` refuses to start.

`TITAN_HOST_EXECUTABLE` is the path of the compiled host. Without it, `titand` looks for `harness-host` next to its own binary. If there is no usable host, it logs a warning and refuses to start sessions, but still runs.

`LocalProcessProvisioner` is the only code that knows how a host is started. Hosts get the daemon's environment without any `TITAN_` variable, plus their own `TITAN_HOST_TOKEN`. Their stderr goes to the daemon's log.

`HostSession` ends once, on whichever comes first: the host exiting, its connection closing, a time limit or the daemon stopping. Ending it revokes the token and stops the host with SIGTERM, then SIGKILL. A new way for a session to fail must go through `end(reason:)`.

On SIGINT or SIGTERM, services stop in this order: `RunningSessions` refuses new sessions, fails starts and running turns, and stops all hosts together. `UnansweredRequests` waits up to 3 seconds for clients to be sent those errors. Then `ConnectionServer` closes the connections. If `titand` is killed outright, hosts exit when their connection drops.

`RoundTripTests` and `ShutdownTests` need the compiled host. `make test-daemon` builds it; before running `swift test` here, run `make host`. Tests of client requests use `FakeSessionLauncher` instead. Tests of host connections use `HostSessionLauncher` with `TestHostProvisioner`, and play the host over a real WebSocket with `TestHost`. Use `HostScript` for a misbehaving host process, and `TestClock` for time limits. A suite's `.dependencies` trait overrides a clock captured earlier, so set the test clock around the whole test body.

The token rules in the root `AGENTS.md` apply here.
