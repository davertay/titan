# Daemon

`titand` serves WebSockets with routes `/client` for clients and `/host` for hosts. `titanctl` is a small utility for talking to `titand`. Both are thin executables, the code lives in the SPMs.

From this folder:

```bash
swift run titand --generate-token  # Listens on TITAN_PORT, default 8482
swift run titanctl status          # In another terminal
```

`TITAN_CLIENT_TOKEN` sets the token for both programs and takes priority. Without it, `--generate-token` keeps a token in `~/Library/Application Support/Titan/client-token`, and clients read it from there. With neither, `titand` refuses to start.

The token rules in the root `AGENTS.md` apply here.
