# Host protocol

The messages between the Swift daemon and the TypeScript Harness Host. Each WebSocket text frame carries one JSON message.

- `host-protocol.schema.json` defines the messages. Its `x-constants` hold the numbers both sides must agree on: the protocol version, the close code for an unsupported version, the size limit, the heartbeat interval and the reconnect limit. Change them there, then update the values quoted below.
- `examples/` holds messages that the tests decode and encode.

Give every new message, command and event type an example in `protocol/examples/known/`. The Swift and TypeScript tests pick up new files automatically.

## Regenerating the types

After changing the schema, run this from the root folder and commit the result:

```bash
make protocol
```

It writes both languages from the one schema:

- `daemon/Sources/HostProtocol/Generated/HostProtocol.swift`
- `host/src/generated/host-protocol.ts`

Never edit those files by hand. The rest of the `HostProtocol` library in `daemon/` is handwritten, and so are the decoding helpers in `host/src/json-coding.ts` that the generated TypeScript imports.

`make lint` runs the generator with `--check`, which changes no files. It fails if either file is out of date, or if a message, command or event type has no example in `examples/known/`. CI runs it too.

The generator needs only `python3`. It supports the schema shapes it needs and stops with an error, naming the definition, on anything else.

## Messages

There is one union per direction, tagged by `type`: `DaemonMessage` (daemon to host) and `HostMessage` (host to daemon). The specific command or event is nested inside a `command` or `event` message.

```json
{"type":"register","protocolVersion":1,"sessionId":"s1"}
{"type":"resume","seq":0}
{"type":"command","id":"c1","command":{"type":"startSession"}}
{"type":"event","seq":1,"commandId":"c1","event":{"type":"sessionStarted"}}
{"type":"command","id":"c2","command":{"type":"sendPrompt","text":"hi"}}
{"type":"event","seq":2,"commandId":"c2","event":{"type":"textDelta","text":"hi"}}
{"type":"event","seq":3,"commandId":"c2","event":{"type":"turnEnd","reason":"completed"}}
{"type":"acknowledgement","seq":3}
{"type":"diagnostic","severity":"error","message":"…","file":"src/session.ts","line":42}
{"type":"heartbeat"}
```

## Rules

### Registration

- `register` is the first frame on every connection and has no `seq`.
- The daemon answers it with `resume`, before anything else. Its `seq` is the last one saved for the session, or 0 if none.
- The daemon refuses an unsupported version by closing the WebSocket with close code 4001 and a readable reason.

### Reconnecting

A session outlives its connections, and a turn carries on while the host is disconnected.

- After `resume`, the host discards the events that the daemon has and resends the rest in order. It sends no event on a connection before that.
- A new connection with the same token replaces the old one. The daemon ignores anything that still arrives on the old one.
- After 5 minutes without a reconnect, the host exits and the daemon ends the session. Time asleep doesn't count, and a reconnect resets the limit. A connection counts once the host has its `resume`.
- After `resume`, the daemon resends every unfinished command, oldest first.
- A daemon that stops for a restart closes its hosts' connections with 1001, and may refuse one that redials with HTTP 503 until it exits. Its hosts keep running.
- A daemon that restarts on the same port and database recognises its hosts by their tokens. Each has 5 minutes from startup to return. It refuses the token of a session that was still starting, so that host exits.

| What happened | Host does |
| --- | --- |
| Normal close, 1000: the session ended | Exits |
| Token refused, HTTP 401 | Exits |
| Protocol version refused, 4001 | Exits |
| The daemon sent a malformed message | Closes with 1007 and exits |
| An event is over the size limit | Exits |
| Any other close, missed heartbeats, or it can't connect | Redials |

### Heartbeats

A connection can die without either side being told.

- Each side sends a `heartbeat` every 15 seconds, however much else it sends. The host starts once it has sent `register`, and the daemon once it has accepted it.
- A side that receives nothing for 30 seconds, which is two missed heartbeats, drops the connection. Any message counts, but a WebSocket ping or pong doesn't.
- It drops the connection at once, without a closing handshake, because a dead peer never answers one. The host then redials, and the daemon waits for it.
- A `heartbeat` has no `seq`, and is never saved or acknowledged.
- Time asleep doesn't count towards the 30 seconds.

### Commands and events

- The daemon creates command ids, which are plain strings. Each is unique within its session, even after the daemon restarts.
- Each command gets exactly one final event: its success event or `error`. Nothing follows an `error` for that command.
- The daemon saves each command before sending it. The command is unfinished until its final event is saved.
- A command created while the host is away goes out when it reconnects.
- The host can receive a command twice, because the daemon can't tell whether it arrived before a drop. The host remembers the id of every command and ignores repeats. It doesn't answer one with an `error`, because the original command's events are resent after `resume`.
- `seq` starts at 1 and counts per session, not per connection.

| Command | Success event |
| --- | --- |
| `startSession` | `sessionStarted` |
| `sendPrompt` | `turnEnd` |

### Acknowledgements

- An `acknowledgement` means that the daemon has saved every event up to and including its `seq`. The daemon never sends one before the commit.
- The daemon saves events in batches and acknowledges only the last `seq` of each batch. Text still reaches clients without waiting for a batch.
- The host keeps every event in memory, with no size limit, until it is acknowledged.
- The daemon ignores an event whose `seq` it already has, and ends the session if a `seq` is skipped.

### Size

- A message from the host is at most 64 KB. The daemon drops a connection that sends a longer one.
- The host exits rather than send a longer event, because it would have to resend it on every new connection.

### Diagnostics

- A `diagnostic` reports a programming error in the host, or a state it can't continue from. The host can send one at any time after `register`.
- It has no `commandId`, because it may belong to no command, and it never affects the command in progress.
- It has no `seq`, and is never saved or acknowledged. Delivery is best effort, and the host's stderr is the backup.
- The host leaves out `file` and `line` when it doesn't know them.
- The host cuts a long `message` short to stay within the size limit.

### Decoding

- An unknown `type`, at the top level or nested, decodes to an `unknown` case that keeps the original JSON. The name `unknown` is reserved, so no message type can use it.
- An unknown enum value, such as a new `turnEnd` reason, is kept. The daemon treats an unknown `severity` as `error`.
- Extra fields on a known type are ignored.
- A missing or mistyped required field is an error, and so is a missing or non-string `type`.
- Empty optional fields are left out, never sent as `null`.
- Integers must stay within ±(2^53 − 1), the largest a JavaScript number holds exactly. TypeScript rejects anything larger.

In TypeScript, call `decodeHostMessage` or `decodeDaemonMessage` with the result of `JSON.parse`. An unknown `type` becomes `{ type: "unknown", raw }`, where `raw` is the original JSON. A failure throws a `DecodingError` whose `path` names the bad field, such as `event.text`.

## Raising the version

Raise `protocolVersion` only for a breaking change: removing or renaming something, changing a type, or adding a required field. New message types, enum values and optional fields don't raise it.

## Examples

Each file holds one JSON message. The folder says what the tests expect:

| Folder | Expectation |
| --- | --- |
| `known/` | Decodes with nothing `unknown` at any level, and encodes to equal JSON |
| `unknown/` | Decodes with something `unknown`, and encodes to equal JSON |
| `invalid/` | Fails to decode |

The subfolder, `daemon-to-host` or `host-to-daemon`, says which union to decode. The tests pick up new files automatically. Give every message, command and event type an example in `known/`; `make lint` checks this.
