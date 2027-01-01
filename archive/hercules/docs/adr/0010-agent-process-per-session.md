---
status: accepted (supersedes ADR-0001)
---

# One agent process per Session

A Session's **Harness** is one long-lived ACP agent process, not a fresh process per Turn. The
connection manager inside `AgentClient` starts it on the Session's first Turn, runs every later Turn on
it as one `session/prompt`, and closes it when nothing needs it any more. Phase code still thinks in
Turns and never sees a process. This replaces [ADR 0001](0001-per-turn-harness-invocation.md).

## Why

ADR 0001 chose a process per Turn because the Claude CLI made it cheap: the session lived on disk,
`--resume` rebuilt it, and process exit marked the end of a Turn. Under ACP
([ADR 0009](0009-adopt-the-agent-client-protocol.md)) none of that holds:

- **The session lives in the process.** A fresh process per Turn would pay a handshake, a capability
  check and a `session/resume` or `session/load` every Turn — and `session/load` replays the whole
  history, which Hercules would have to throw away each time.
- **The Turn boundary is the protocol's.** A Turn ends when `session/prompt` returns its stop reason,
  so process exit is no longer needed to mark it.
- **Stopping has a protocol primitive.** `session/cancel` stops one Turn and leaves the Session
  usable, which ADR 0001 said a long-lived process lacked.
- **One Turn per Session at a time** is enforced by the connection manager, which refuses a second
  Turn on a busy Session.

What ADR 0001 got right still stands: a Session outlives its process. App-restart resilience comes from
reconnecting — a Session with no process gets a fresh one on its next Turn, which reopens the agent's
side of it — so closing a process is always safe.

## Lifecycle

- **Start.** The first Turn starts the Phase's tested Agent profile, performs the handshake, and opens
  the Session with `session/new`.
- **Turn.** One `session/prompt` on the running process.
- **Stop.** Cancelling a Turn's task sends `session/cancel` and waits a bounded grace (3 s) for the
  prompt to return with the `cancelled` stop reason. An agent that answers keeps its process; one that
  doesn't is killed. The Turn ends as cancelled either way.
- **Close.** A process comes down when nothing needs it:
  - an **unattended** Session's (Execute, Validate) as soon as its Turn ends — the process has exited
    by the time the Turn returns;
  - a **Chat**'s after about ten minutes without a Turn;
  - every Session of a Workflow when its window closes, after the window's agents are stopped.

  A Session asked to close mid-Turn closes when the Turn ends. The next Turn on a closed Session
  reconnects, so closing is invisible to the user apart from the reconnect's latency.
- **Crash.** A crash fails the Turn with the stderr tail and drops the process; the next Turn
  reconnects.
- **Quit.** Quitting stops every open Workflow's agents and waits a bounded time (12 s) for the Turns
  in flight to come down — wide enough for a declined question's grace, the `session/cancel` grace and
  a kill — then lets the app go. A Chat process between Turns needs no waiting on: its input closes
  when the app exits, and an ACP agent exits when it does.

The grace, the idle timeout and the quit drain all run on the injected continuous clock, so tests
drive them without sleeping.

## Consequences

- **Idle processes cost memory.** Node-based adapters are heavy. Execute runs Issues one at a time and
  closes each process with its Turn, and Chats close after the idle timeout, so the number running
  stays small.
- **A per-Turn process no longer scopes a per-Turn capability.** ADR 0001 sanctioned a Turn carrying
  an MCP server the rest of its Session lacked, because each Turn had its own argument vector. An ACP
  agent takes its servers once, in `session/new`, so per-Turn tools need another mechanism, decided
  separately.
- **A stopped Turn usually keeps its process.** Only an agent that ignores `session/cancel` is killed,
  so stopping a Chat Turn doesn't cost the next Turn a reconnect.
