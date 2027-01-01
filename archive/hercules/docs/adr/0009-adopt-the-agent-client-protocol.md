# Adopt the Agent Client Protocol

The Harness is an **ACP** agent, not the Claude Code CLI. Hercules starts the agent an **Agent
profile** names, speaks the Agent Client Protocol to it over stdio, and keeps one process per
Session. Every Turn is one `session/prompt` on that process. The CLI path — its argument rendering,
the stream-json projector, the StopFailure hook, the `--allowedTools` derivation, the binary-path and
extra-arguments settings, and the per-Workflow "trust repository settings" opt-in — is deleted in the
same change rather than kept beside it.

This overturns the process model of [ADR 0001](0001-per-turn-harness-invocation.md): a Turn no
longer is a process.

## Why

The CLI is an interactive tool, not a contract. Its flags and stream-json events drift between
releases, which was manageable for one developer and is a liability once Hercules ships to others.
ACP is a versioned JSON-RPC contract that many agents speak — Claude, Codex and OpenCode among them,
some through adapters — so one pinned schema reaches all of them.

Billing is tied to each vendor's own client. Talking to each vendor's agent over ACP lets it sign in
with its own account, so Hercules has no billing path and stores no credentials of its own.

The alternatives considered:

- **Keep the Claude CLI.** Unversioned, and Claude only.
- **The Claude Agent SDK.** Typed, but TypeScript and Python only, with the CLI's billing rules; the
  Claude ACP adapter wraps it anyway.
- **Each vendor's own protocol** (Codex's app-server, OpenCode's HTTP API). Good contracts, but one
  integration per vendor; all of them are reachable through ACP.
- **Driving the agents' terminal UIs.** The screen is ANSI output, so Turn data would be unreadable.

## Consequences

- **One process per Session, kept across Turns.** ACP sessions live in the agent process, so the
  per-Turn process of ADR 0001 would mean a handshake and a session reload every Turn. The
  connection manager inside `AgentClient` starts the process on a Session's first Turn and reuses it
  for the rest; Phase code still thinks in Turns and doesn't see the difference. How a Turn is stopped
  and when a process is closed is [ADR 0010](0010-agent-process-per-session.md).
- **The Turn boundary is the prompt's response.** A Turn ends when `session/prompt` returns its stop
  reason. `end_turn` is a clean Turn; any other stop reason, an error answer, a crash, or a line that
  isn't ACP fails it. A crash fails the Turn with the tail of the agent's stderr.
- **A Session outlives its process.** When a Session's process is gone — the app restarted, the agent
  crashed, the process was closed — its next Turn starts a fresh one from the Session's recorded
  profile and reopens the agent's session with `session/resume`, or `session/load` when resume isn't
  offered. History the agent replays during `session/load` is thrown away: the Workflow database is
  the only source of history, so reopening a Session never duplicates its Transcript.
- **Capabilities are checked, not assumed.** The handshake requires Hercules's protocol version, a
  way to resume or load a session. An agent lacking one fails its profile's Test, and fails at
  Session start with a message naming what is missing. Extra directories were required too, until
  ADR 0013 was amended to send them to every agent, whether or not it advertises them.
- **A Session records its agent.** Beside Hercules's own Session id, the Session row records the
  agent's session id and the Agent profile it started with. Later Turns use that profile, never the
  Phase's current choice in Settings, and a profile that hasn't passed its Test can't start a Session.
- **The user's agent setup is trusted.** Hercules no longer rewrites an agent's configuration: no
  setting-source flags, no tool allowlist. It answers the permission requests the protocol gives it by
  policy instead ([ADR 0011](0011-trust-the-users-agent-setup.md)), and the per-Workflow trust opt-in
  goes, since there is nothing left for it to widen.
- **The Transcript is projected from `session/update`.** Its rows are message runs, tool calls
  updated in place by id, plans and usage, each beside the original JSON ([ADR 0002](0002-transcript-format.md)).
- **Claude-era Workflows are abandoned.** Their Sessions can't be reopened, and the schema changes
  without a migration path for them.
- **Some behaviour waits for follow-up work.** Skills, per-Turn tools and `ask_user` questions were
  delivered through CLI flags and don't yet reach an ACP agent.
