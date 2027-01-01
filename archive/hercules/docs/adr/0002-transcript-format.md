---
status: accepted (revised for ACP; the original file format was superseded by ADR-0003)
---

# Transcript format: ACP updates projected into message runs, tool calls, plans and usage

The Transcript is shaped around the ACP `session/update` notifications a Turn streams, not around
any one vendor's content blocks. As each update arrives it is projected into the Workflow database
(ADR 0003):

- **Message runs.** Consecutive agent message chunks are one row, and consecutive thought chunks
  another. A run ends when another row starts, so text that resumes after a tool call is a new run.
- **Tool calls.** One row per ACP tool-call id, updated in place as the call's status, content and
  locations change, so each call appears once however many updates it took.
- **Plans.** The Turn's latest plan. ACP resends the whole plan each time, so each update replaces it.
- **Usage.** The Turn's latest context tokens, context window and cost, recorded on the Turn. ACP
  reports cost for the whole Session, so a Turn's figure is cumulative. An agent may keep that total
  in its process, though, so a Turn on a fresh process can count from zero again. A Turn's own cost
  is its figure less the one before, or all of it when the figure dropped.
- **Raw JSON.** Every projected update's original JSON, stored beside the row it was projected into.

Updates the Transcript doesn't project (available commands, mode changes and the like) are dropped.
Tool-call content, locations and plan entries are stored as ACP JSON rather than broken into columns.

## Why

The previous rows were Claude content blocks (text, thinking, tool use, tool result), which an ACP
agent doesn't send: a tool call and its result are one call updated over time, and a message arrives
as chunks. Projecting ACP onto those rows lost statuses, locations and plans, and split one call
across rows. Shaping the rows around ACP's own units keeps them the same whichever agent produced
them.

The raw JSON is the forward-compatibility hedge ADR 0003 gave up: rows are projected at write time,
so a projection bug or a new ACP field can be investigated, and in principle re-projected, from what
the agent actually sent.

## History

This ADR first recorded a per-Session `transcript.jsonl` mixing passthrough stream-json with
`hercules.*` framing lines. ADR 0003 replaced the file with rows in the Workflow database; this
revision replaces those rows' Claude content-block shape. Claude-era Transcripts are abandoned, not
migrated.
