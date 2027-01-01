---
status: accepted (supersedes ADR-0004; amends ADR-0008; amended by ADR-0014: the house rules name `mcp__hercules__ask_user`; amended 2026-12-09: extra directories go to every agent, and the extra directory is the folder of every Skill)
---

# Skills through the prompt preamble and `load_skill`

A Phase's **Skill** reaches the agent by three routes, and none of them is a system prompt:

- **The prompt preamble.** A Session's first Turn leads its prompt with a block of Hercules's own: the
  house rules, the tools switched on for that Turn, and the active Skill in full, with its folder's
  path. A later Turn gets a short note only when its switched-on tools or its Skill changed since the
  Turn before. The note says exactly what changed — which tools went on or off, which Skill replaced
  which — and carries a new Skill in full. A Turn where nothing changed gets no note.
- **`load_skill`.** A tool on the `hercules` MCP server, attached to every Session and never switched
  off. It returns the active Skill's text and the absolute path of its folder, so the agent can re-read
  the Skill at any time, and in particular after its context is compacted.
- **An extra directory, or its absolute path.** The bundle's skills folder, which holds every Skill's
  folder, is among the extra directories at `session/new`, and again at `session/resume` or
  `session/load` when the Session reconnects, so the agent can read the supporting files and scripts
  of whichever Skill a Turn runs under. Hercules sends them even to an agent that doesn't advertise
  `sessionCapabilities.additionalDirectories`, and logs that it did. An agent that ignores them
  reaches the folder by the absolute path the preamble and `load_skill` give it.

The Skill is **per Turn**, not pinned on the Session. `StartRequest`, `SendRequest` and `ChatEngine`
carry `skill: SkillResource?`; the Agent records its `SKILL.md` on the Turn's row
(`turn.skillPath`). `load_skill` reads the running Turn's row, as the switched tools do
([ADR 0012](0012-per-turn-tool-switches-through-the-store.md)), and the Agent reads the Session's
previous Turn to decide whether a note is due. The preamble is a content block of its own ahead of the
user's text, and the Turn's row records the user's text alone, so the Transcript shows what the user
typed. This replaces [ADR 0004](0004-skill-injection-via-append-system-prompt-file.md).

## Why

ADR 0004 injected the Skill with the Claude CLI's `--append-system-prompt-file`, re-passed on every
Turn. ACP ([ADR 0009](0009-adopt-the-agent-client-protocol.md)) has no system prompt: `session/new`
takes a working directory, extra directories and MCP servers, and a Turn is a list of content blocks.
The prompt is the only channel every ACP agent reads.

Sending the whole Skill on every Turn would keep it freshest, but it repeats a long document the agent
already has, and re-asserts it on every follow-up of a Chat as if it were new. Sending it once risks
the opposite: an agent that compacts its context can lose it. The preamble sends it once and whenever it
changes, and `load_skill` covers the loss.

## Considered options

- **Preamble on the first Turn, notes on change, `load_skill` (chosen).** Every ACP agent reads the
  prompt, so it works on any agent without an extension. The note keeps a mid-Session change explicit,
  which matters because Allocate resumes the Design Session under to-issues or to-prd.
- **The whole preamble on every Turn (rejected).** Simple and never stale, but it costs the Skill's
  length on every Turn of a long Chat, and a restated Skill reads to the model as a fresh instruction.
- **The agent's own skill mechanism (rejected).** Claude Code's skills, Codex's `AGENTS.md` and
  OpenCode's rules each work differently, and some are model-invoked rather than always on. Using them
  would mean writing into each agent's config per Workflow, which the trusted-setup principle
  ([ADR 0011](0011-trust-the-users-agent-setup.md)) rules out.
- **`load_skill` alone (rejected).** The agent would have to be told to call it, and a model that
  doesn't call it runs without its Skill and nothing shows.
- **An extra directory and "read this file" (rejected).** The Skill becomes a document the model is
  advised to read, not instructions it has in front of it. The skills folder is still passed, for the
  files a Skill refers to.

## Consequences

- `Session` loses `skillFiles`, and `StartRequest` loses it too. The Skill is given per Turn, so an
  engine that resumes a Session another engine started runs its Turns under its own Skill.
- Every Phase delivers its Skill the same way: Design (grill-me), the PRD checkpoint (to-prd),
  Allocate (to-issues), Execute (implement-issue) and Validate (each Persona's review Skill). TestChat
  has none. Phases no longer pass the Skill's folder as `addDirs`; the Agent adds the skills folder.
- The house rules are no longer attended-only. They go at the head of every Session's first Turn and
  cover `load_skill`, the switched tools and asking the user; the section on asking says what to do
  when `ask_user` is off. This amends [ADR 0008](0008-blocking-ask-user-as-a-stdio-mcp-tool.md), which
  appended them to the system prompt of attended Turns. They still name `mcp__hercules_ask__ask_user`,
  as Claude Code shows it, beside the plain `ask_user` other agents may show.
- A preamble is weaker than a system prompt: it is part of the conversation and can be compacted
  away. `load_skill` is the mitigation. The house rules tell the agent to call it when unsure.
- ACP fixes extra directories when a Session is opened or reopened, and reopening for a Skill change
  would cost what [ADR 0010](0010-agent-process-per-session.md) exists to avoid. So the extra directory
  is the skills folder, not the active Skill's own: a Skill a later Turn switches to, as when Allocate
  resumes the Design Session, is readable from the start, with no reconnect. Every Session gets it,
  including one that starts with no Skill. Amended 2026-12-09: only the active Skill's folder was
  passed before, so a Skill changed mid-Session was an extra directory only from the next reconnect,
  and the agent read it by absolute path until then. Working on Hercules itself hid the gap, since
  the worktree holds a copy of every Skill.
- **Amended 2026-12-09: extra directories are a soft capability.** Grok (`grok agent stdio`) and
  OpenCode don't advertise `additionalDirectories`, and requiring it shut them out for one route of
  three. Connecting a profile and opening a Session now require only resume or load. Hercules still
  sends `additionalDirectories` to an agent that doesn't advertise it: Grok takes them anyway, as
  workspace paths, and an agent that ignores the field reaches the skills folder, the inputs root and
  any added directories by absolute path, which the read-only permission policy already allows it to
  read ([ADR 0011](0011-trust-the-users-agent-setup.md)). Sending a field the agent didn't advertise
  goes beyond what ACP promises. An agent that rejected it would still pass its profile's Test, which
  opens a Session without extra directories, and fail only when a real Session opens. An agent whose own sandbox blocks reads outside
  its working directory can't open the Skill's files. That is the user's agent configuration to fix,
  and Hercules doesn't work around it.
- "The previous Turn" is the Session's latest by creation time that the agent is known to have
  received: one that ended cleanly, or that the agent sent updates for. A Turn that failed without a
  word from the agent, such as a refused prompt, may never have reached it, so the Turn after it is
  compared against the one before — or, after a failed first Turn, gets the whole preamble again.
  The agent may then hear the preamble twice, which is better than never.
