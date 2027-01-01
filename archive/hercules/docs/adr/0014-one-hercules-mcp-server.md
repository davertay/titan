---
status: accepted (amends ADR-0008, ADR-0012 and ADR-0013)
---

# One `hercules` MCP server

Every Session is opened with **one** stdio MCP server, `hercules`, and it serves every Hercules tool:
`load_skill`, `create_issue`, `write_artifact`, `ask_user`, and Validate's `propose_issue` and
`submit_review`. The `hercules_ask` server is gone. The app binary is re-executed with one subcommand,
`--mcp-server`, parsed by one launch type, `HerculesMCPLaunch`, and the Session's question channel
(`--question-channel`) is a required operand beside the Store path and the Workflow and Session ids.

How a tool is switched is unchanged from [ADR 0012](0012-per-turn-tool-switches-through-the-store.md).
`ask_user` is listed in every Session and refused unless the Session's running Turn switches it on, and
its switch stays its own flag, `turn.askUserSwitchedOn`, apart from `turn.switchedOnTool`.

## Why

`ask_user` got its own server name in [ADR 0008](0008-blocking-ask-user-as-a-stdio-mcp-tool.md) because
the writers were a per-Turn override that replaced the Session's servers by name: two descriptors named
`hercules` collapsed into one, and the question tool was dropped on the very Turn that needed it beside
`write_artifact`. ADR 0012 removed the override. Servers are fixed at `session/new` and tools are
switched in the Store, so nothing collides any more and the second name bought nothing. It still cost a
second child process per Session, a second subcommand and launch parser, and a paragraph of house rules
explaining two servers to the agent.

## Considered options

- **Fold `ask_user` into `hercules`, switches untouched (chosen).** One server, one wire contract, and
  the smallest change: the server's `tools/call` seam routes `ask_user` to the handler it already had
  and every other tool to the one they already had.
- **Make `ask_user` a case of `TurnTool` too (rejected).** An attended finalization Turn switches on
  `write_artifact` and `ask_user` together, which a single-valued `switchedOnTool` can't say. It would
  need a schema migration for no gain.
- **List `ask_user` only where a Turn can be attended (rejected).** Execute and Validate Turns are never
  attended today, but attendedness is a property of the Turn, not of the Session's kind. Listing by kind
  would bake the kind back in.
- **Per-tool launch flags (rejected).** The original shape of the consolidation, from when a Turn chose
  its tools at launch. The Turn row already says which tools answer.

## Consequences

- Claude Code shows the tool as `mcp__hercules__ask_user`, where it was `mcp__hercules_ask__ask_user`.
  The house rules name one server and keep the longer-name hint. This amends ADR 0008 and
  [ADR 0013](0013-skills-via-the-prompt-preamble-and-load-skill.md), which both name the old one.
- A blocked `ask_user` call now shares a connection with the other tools. The SDK dispatches each
  handler off its receive loop, so `load_skill` or `write_artifact` is answered while a question is
  still on screen. A test pins it.
- `--question-channel` is required, so there is no server without a channel. A launch missing it is
  refused, as one missing the Store path is.
- `MCPServer.questionAsker`, `HerculesMCP.askServerName`, `--mcp-ask-server`, `--mcp-issue-server`,
  `IssueMCPLaunch` and `AskUserMCPLaunch` are gone. The `IssueMCP` module keeps its name.
- A Session opened before this change gets the one server when it reconnects, but its agent was told
  about `hercules_ask` in a preamble that isn't resent. Nothing is done about it: the house rules already
  say to search for a tool by name.
- The two recorded adapter scripts were edited by hand to the new name, noted in their README, and
  not re-recorded.
