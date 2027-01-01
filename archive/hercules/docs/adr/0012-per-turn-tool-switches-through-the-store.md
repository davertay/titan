---
status: accepted (amends ADR-0006 and ADR-0008; amended by ADR-0014: `ask_user` is served by the one `hercules` server)
---

# Per-Turn tool switches through the Store

Hercules's own MCP tools are **attached to every Session at `session/new` and switched on per Turn**.
They are no longer attached to the one Turn that needs them. The Agent opens every Session with one
stdio server, `hercules` (the app binary re-executed, [ADR 0006](0006-mcp-write-tools-via-stdio-store-bridge.md)).
The server serves `create_issue` and `write_artifact`, plus `propose_issue` and `submit_review` for a
Validate Session. A Turn that may use a switched tool says so on its own `turn` row, and the server
reads that row on every call:

- **Allocate's commit Turn** switches `create_issue` on.
- **The Design summary and PRD finalization Turns** switch `write_artifact` on. The switch carries the
  Artifact's destination path, which replaces the old `--artifact-path` launch flag.
- **Every other Turn** switches neither on.

A call to a switched-off tool is refused with a tool error saying the tool isn't available this Turn
and not to retry it. `propose_issue` and `submit_review` aren't switched: a Validate Persona may
propose fixes, and hand back its Summary, for its Session's whole life.

**`ask_user` is switched the same way.** Its own server, `hercules_ask`, is attached to every Session
beside `hercules`. Its switch is a separate flag on the row, `turn.askUserSwitchedOn`, because an
attended finalization Turn needs both `write_artifact` and a last question. An **attended** Turn, one
that brings a question handler, switches it on. Those are the Chat-backed Design, Allocate and TestChat
Turns. Execute and Validate Turns leave it off, so their calls are refused and a question nobody will
answer can't wedge a background run. The question channel belongs to the Session, not the Turn, so the
one server started at `session/new` reaches it on every Turn. The app serves the channel only while an
attended Turn runs, and clears it whenever the Session gets a fresh agent process.

## Why

Under the Claude CLI every Turn was a fresh process ([ADR 0001](0001-per-turn-harness-invocation.md)),
so a Turn could carry its own `--mcp-config`. The writers were **per-Turn overrides**: the finalization
Turn got the artifact writer and the commit Turn got the issue writer, while every grill and proposal
Turn had neither. "Only the commit Turn can write Issues" held because no other Turn had the tool.

ACP fixes a Session's MCP servers when the Session is opened or reopened, and a Session is now one
long-lived process ([ADR 0010](0010-agent-process-per-session.md)). A Turn can't add a server, so the
override had nowhere to go. The guarantee has to move from *which tools the agent has* to *which tools
answer*.

## Considered options

- **A switch on the Turn row, checked by the server on every call (chosen).** The Store is already the
  only channel between the app and its MCP servers (ADR 0006). The Turn is exactly what the switch
  lives for, so it sits on the Turn's own row: `turn.switchedOnTool` and `turn.artifactPath`. The
  server reads the Session's running Turn, the latest unfinished one. The switch goes off when that
  Turn is finalized or the next one starts, so there is no separate clean-up to forget or to lose in a
  crash.
- **A separate switch table the model sets and clears around the Turn (rejected).** It works, but it
  needs a clean-up after every Turn, including the ones that throw, and a crashed app leaves a switch on
  until something clears it.
- **Reopening the Session with different servers for the Turn (rejected).** `session/resume` takes
  servers too, but that means closing and restarting the agent process on every switched Turn. That is
  the cost ADR 0010 exists to avoid, and not every agent can resume.
- **Keying the switch by Workflow rather than Session (rejected).** Simpler launch arguments, but a
  commit Turn would switch `create_issue` on for every Session of the Workflow at once.

## Consequences

- The Agent attaches the server itself, in `AgentClient.start` and on reconnect. Only the Agent knows
  the Session's id before `session/new`, and the server needs it (`--session-id`) to find its Turn.
  Phase code no longer builds MCP descriptors. `Session`, `StartRequest`, `ChatEngine` and
  `WorkflowContext` lose their MCP-server fields.
- `SendRequest` loses its per-Turn `mcpServers` override. In its place, `StartRequest` and
  `SendRequest` carry `switchedOnTool: TurnTool?`, and `ChatEngine.send` takes `switchingOn:`. The Agent
  writes the switch onto the Turn row it inserts, and the row's finalization turns it off.
- The artifact server (`--mcp-artifact-server`) is folded into the issue server. There is one
  `hercules` server per Session, and the fully qualified tool names (`mcp__hercules__create_issue`,
  `mcp__hercules__write_artifact`, `mcp__hercules__propose_issue`) are unchanged.
- The agent always sees `create_issue` and `write_artifact` in its tool list. Their descriptions say
  they work only when the host switches them on, and the refusal tells the model not to retry. A model
  that calls one on an ordinary Turn gets a clear error, and nothing is written.
- `write_artifact`'s destination still never comes from the model. It now comes from the Turn's switch
  rather than a launch flag.
- This amends ADR 0006: the servers are no longer spawned per Turn, and "the DB path and `workflowID`
  are launch arguments" now includes the Session id. It amends ADR 0008 too: the writers no longer
  arrive as a per-Turn override, so the "replaces rather than merges" collision it guarded against is
  gone. The consolidation it deferred is done here for the writers. `ask_user` keeps its own server
  name, and is switched too. Its server now takes `--db` and `--session-id` beside a Session-scoped
  `--question-channel`.
