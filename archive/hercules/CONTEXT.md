# Hercules

Hercules is a macOS agentic coworking app. It launches and orchestrates AI agent processes, spoken
to over **ACP**, to do work on the user's behalf, and presents their output to the user.

## Language

### App-level

**Workflow**:
A stream of work applied to a repo — a refactor, a new feature, a debugging campaign. The
top-level unit of organisation in the app; deleting a Workflow deletes all its on-disk state in
one go. A Workflow bundles one **Worktree**, one or more **Sessions**, the Phases' document
**Artifacts**, and a single per-Workflow SQLite database under one root directory
(`~/.hercules/workflows/<workflow-id>/`).
_Avoid_: Project (overloaded with Xcode/Swift project), task, job.

**Phase**:
One of the five named stages a Workflow moves through — Design, PRD, Allocate, Execute,
Validate. Each Phase consumes the prior Phase's output and produces its own; the set is fixed
and ordered. The left-hand sidebar of a Workflow window lists the Phases.
_Avoid_: Step (reads as atomic, and clashes with the per-issue units inside Execute), Stage.

**Artifact**:
A Phase's durable output, consumed as the next Phase's input. Document Artifacts (the Design
summary, the PRD) are markdown files in the Workflow directory; structured Artifacts (the Allocate
Issues) are rows in the Workflow's database. A Phase is unlocked once the Artifact it
consumes exists.
_Avoid_: Output, result, deliverable.

**Issue**:
A single bite-size unit of implementation work — small enough for an Agent to complete in one shot
— carved out of the PRD and Design summary by the Allocate Phase. The Allocate Phase's structured
Artifact: a row in the Workflow's database carrying the bulk of the spec as a text body alongside
distinct **number**, **title**, **dependencies**, and **status** fields. The Issues of a Workflow
form a dependency graph; the Execute Phase works them in dependency order.
_Avoid_: Ticket, task (reserve for everyday speech), story, GitHub issue (see Flagged ambiguities).

**Open Session**:
Continuing a behind-the-scenes run's **Session** interactively, after its run has ended: from an
Execute Issue's or a Validate Persona's inspector, a modal sheet shows the Session's whole **Transcript**
over a composer and sends the user's messages as **Attended** Turns of that same Session, under its own
**Skill** and with no **Switched tool** on. It opens the latest Session, only while no Turn holds it, and
the sheet can't be dismissed while one of its Turns is **In flight**. Dismissing the sheet closes the
Session's process. An Issue's opens only while the run loop is stopped and no Persona is reviewing; its
sheet Turn writes to the Workflow's **Worktree**, so the run loop, the Personas' reviews, Open Pull
Request and a Persona's Open Session all wait for it. A Persona's opens while other Personas review; its
Session stays read-only, blocks nothing in Execute, and can still propose Issues, but a sheet Turn never
changes the review's **Summary** — Re-run does that.
_Avoid_: Resume (a Turn resumes its Session whatever the surface), take over (the running Turn is
never taken over).

**Skill**:
A prompt document shipped in the app bundle, in a folder of its own, that defines a Phase's agent
behavior — grill-me for Design, to-prd for PRD, to-issues for Allocate, implement-issue for Execute,
and a review Skill per Validate **Persona**. A Skill is given per **Turn**, so a Session can change
Skill between Turns, as when Allocate resumes the Design Session. It reaches the **Harness** by three
routes: the **preamble** that leads a Session's first Turn carries it in full, and a later Turn under a
different Skill carries a note with the new one; the `load_skill` tool hands its text and its folder's
absolute path back at any time, so the agent can re-read it after compaction; and the bundle's skills
folder, which holds every Skill's folder, is one of the Session's extra directories, so the agent can
read the files and scripts of whichever Skill a Turn switches to. Extra directories go to every agent;
one that ignores them reaches the folder by absolute path (ADR 0013).
_Avoid_: Prompt (too generic), template, system prompt (ACP has none; that was the Claude-era
mechanism), persona (reserve for the Validate review personas).

**Preamble**:
The block Hercules puts ahead of the user's text in a Session's first **Turn**: the house rules, the
**Switched tools** on for that Turn, and the active **Skill**. A later Turn gets a short note instead,
and only when its switched-on tools or its Skill changed since the last Turn the agent received; the
note says what changed. The Transcript records the user's text alone (ADR 0013).
_Avoid_: System prompt (it is part of the conversation, and can be compacted away), header, prefix.

**Worktree**:
The git working tree the Workflow operates in. Created by the app (commonly as a `git worktree`
so changes are isolated from the user's primary checkout). Passed to the **Agent** module as
the **Harness**'s cwd at Session start; pinned on the Session for resume. One Workflow has one
Worktree; many Sessions in the Workflow share it. Its branch starts as `hercules/<short-id>` (the
Workflow id's first eight hex digits) and is renamed once, just before Validate's first push, to
`hercules/<slug>` — the Workflow's slug, or one derived from its title. A branch the user switched or
renamed by hand is left alone, and an existing branch of that name blocks the push. The worktree's
folder never moves.
_Avoid_: Checkout, repo (the worktree is a view of a repo, not the repo itself).

### Agent-level

**Agent**:
The local Swift module that owns the lifecycle of **Harness** subprocesses and exposes a typed
Swift API for talking to them. Knows nothing about **Workflows** — it operates purely on
**Sessions**. Also used informally for the LLM-side participant in a conversation (see
"Flagged ambiguities" below).
_Avoid_: Worker, runner, executor.

**Harness**:
An **ACP** agent process that the **Agent** module starts from an **Agent profile** and talks to
over stdio — one per **Session**. It is started on the Session's first **Turn**, taken through the
ACP handshake and `session/new`, and then kept running for the Session's later Turns while the app
runs. Any agent that speaks ACP and passes the capability check can be a Harness (Claude, Codex and
OpenCode through their ACP adapters, among others).
_Avoid_: Claude (ambiguous with the model), CLI (too generic), process (implementation detail),
adapter (only some agents need one).

**ACP**:
The Agent Client Protocol: a versioned JSON-RPC contract over stdio between a client (Hercules) and a
coding agent (the **Harness**). Hercules pins one version of its schema and generates Swift types from
it. The pieces Hercules uses are `initialize` (the handshake and capability check), `session/new`,
`session/prompt` (one **Turn**), the `session/update` notifications the agent streams during a Turn,
and `session/request_permission`, which Hercules answers by policy (ADR 0009).
_Avoid_: Agent protocol (too generic), MCP (a different protocol: Hercules's own tools are MCP
servers the Harness starts).

**Agent profile**:
How to start one **Harness**: a name, a command, its arguments and its environment, plus a hint on
where to log in. Profiles live in the app's Settings; a few ready-made ones (Claude, Codex, OpenCode, Grok)
ship with the app, Disconnected; Hercules never starts an agent on its own. A profile must be
**Connected** before a Phase can use it. The user connects it in Settings with Connect Agent (Update
Connection once it is Connected): a real start and ACP handshake with the capability check, then a
throwaway `session/new`. Connecting saves the models the agent offers on the profile. It also puts its
throwaway Session on each model in turn and saves the Effort and Fast mode options the agent offers on
each, and on its default model. A model the agent won't switch to doesn't fail the connect; it is saved
with no options. Last, it sends one tiny prompt on the agent's default model — only a real prompt shows
whether the agent is logged in — and an agent that refuses or fails it fails the connect. A profile
that isn't Connected is **Disconnected**, with a reason when one is known: not logged in, the agent
refused a saved model, Effort or Fast mode, or the last connect failed. A Session's agent failing to
start disconnects its profile only when the failure is definitive — it refuses a saved model, Effort or
Fast mode, or says it isn't logged in; an agent that exits, times out or garbles its output may start
next time, so the profile stays as it was. Changing how the profile starts
disconnects it and drops the models and their options; renaming it or changing its login hint doesn't. Each Phase
chooses one profile; a **Session** records the profile it started with and keeps using it, whatever
the Phase's choice becomes later. The profile picks the agent; the Phase's **Phase model** picks the
model it runs on. Hercules stores no credentials: an agent logs in through its own CLI.
_Avoid_: Agent config, provider, backend, model (a profile picks an agent, not a model).

**Phase agent choice**:
What a Phase runs with, chosen in Settings: its **Agent profile**, and the model, effort and fast mode
it asks that profile's agent for. Each part but the profile may be left on "Agent default". The model,
effort and fast mode values belong to the profile's agent, so choosing another profile for the Phase,
or deleting the profile, clears them. Only a Connected profile can be chosen. The first profile to
connect becomes the shared choice when it has none — the one thing Hercules assigns on its own — and
Phase Setup can't be opened until a profile is Connected. Deleting a chosen profile moves its choices
to another Connected profile, or leaves them with none when no Connected profile is left. A chosen
profile that disconnects stays chosen, under a warning, so reconnecting it is enough.
One shared choice, made under Settings › Agents › Phase Setup, configures every Phase while its **Use for
all Phases** toggle is on, which it is by default. Every **Session** follows its Phase's choice, so
Validate's review Personas follow Validate and the test chat follows Design. Turning the toggle off gives
each Phase its own choice, starting from a copy of the shared one; a Phase keeps its own choice while
the toggle is back on, unused, and returns to it the next time the toggle is turned off. The PRD Phase
runs no Session and has no choice.
_Avoid_: Phase config, Phase settings.

**Phase model**:
Part of the **Phase agent choice**.
The model a Phase's **Agent profile** runs on, chosen in Settings beside the profile from the models
connecting the profile saved, or "Agent default", which leaves the agent on its own default. Each time
Hercules starts an agent process for a **Session** of the Phase, whether to open it or to reopen it,
it asks the agent for the model as Settings has it at that moment, with `session/set_config_option`
before the prompt. An agent that no longer offers it, or refuses it, fails the start rather than
falling back to its default. Unlike the profile, the model isn't recorded on the Session, so a new
choice reaches a Session the next time its agent is started. A running agent is never switched
between Turns. Model values belong to one agent, so a Session reopens on its agent's default whenever
the Phase has since moved to another profile. For the same reason, choosing another profile for the
Phase puts it back on "Agent default", and deleting a profile does the same for every Phase that used
it. A model the agent doesn't list is pinned through the profile's own arguments or environment
instead.
_Avoid_: Profile model (the model belongs to the Phase, not the profile).

**Effort**:
Part of the **Phase agent choice**.
How hard the Phase's agent thinks: the agent's first select option in category `thought_level`
(Claude's `effort`, Codex's `reasoning_effort`). It is chosen in Settings, on a second line under the
**Phase model**, from the values connecting the profile saved for the Phase's model — the agent's default
model's for "Agent default" — or "Agent default", which leaves the agent on its own. Its values are
shown as the agent names them, Claude's own literal "Default" among them. The picker appears only when
the model offers Effort. It follows the **Phase model**'s rules: each time Hercules starts an agent
process for a **Session** of the Phase, it asks for the Effort with `session/set_config_option` right
after the model, checked against the agent's latest answer, since switching the model can change what
it offers. An agent that doesn't offer it, or refuses it, fails the start. It isn't recorded on the
Session, is sent on reopen only while the Phase is still on the Session's profile, and is cleared with
the profile. Choosing another model keeps it while connecting the profile found it on the new model too,
and puts it back on "Agent default" otherwise.
_Avoid_: Reasoning effort, thinking level, thought level (the agent's own names for it).

**Fast mode**:
Part of the **Phase agent choice**.
Whether the Phase's agent answers faster on models that support it: the agent's first select option in
category `model_config` (Claude's `fast`; Codex offers none). It is chosen in Settings beside the
**Effort**, from a picker rather than a toggle, so Hercules hard-codes no on/off values: "Agent default"
naming the agent's own default, then the values connecting the profile saved for the Phase's model (On and
Off for Claude). The picker appears only when the model offers Fast mode. It follows the **Effort**'s
rules: each time Hercules starts an agent process for a **Session** of the Phase, it asks for Fast mode
with `session/set_config_option` right after the Effort, checked against the agent's latest answer. An
agent that doesn't offer it, or refuses it, fails the start. It isn't recorded on the Session, is sent
on reopen only while the Phase is still on the Session's profile, and is cleared with the profile.
Choosing another model keeps it while connecting the profile found it on the new model too, and puts it
back on "Agent default" otherwise.
_Avoid_: Fast toggle, speed mode.

**Session**:
A resumable conversation, identified by Hercules's own session ID (UUID). Beside it the Session
records the **Harness**'s own id for it, as `session/new` returned it, and the **Agent profile** it
started with. Pinned at start time to a **Worktree**, an **AgentMode**, a **kind** (the surface it
serves — Design, PRD, or TestChat) and its Agent profile; these cannot change across Turns. The kind
scopes the Session to one **Chat**, so several Sessions can share a Workflow's database without their
Turns bleeding together — one Session per (Workflow, kind) (ADR 0005). One Harness process serves a
Session until nothing needs it: it closes when an unattended Turn ends, about ten minutes after an
attended one with no Turn since, when its Workflow window closes, or when the surface it was opened in
is dismissed. A Session outlives its process; its next Turn reconnects (ADR 0010).
_Avoid_: Conversation (use for the user-facing concept only), thread, chat (lowercase — reserve
**Chat** for the user-facing surface below).

**Turn**:
A single user prompt plus the assistant response it elicits. Each Turn is one ACP `session/prompt`
request on the Session's long-lived **Harness**; the Turn ends when the request returns its stop
reason. A Session is an ordered series of Turns, and runs at most one at a time. Stopping a Turn sends
`session/cancel` and gives the agent a short grace to end it as `cancelled`; an agent that doesn't is
killed.
_Avoid_: Message (a Turn contains multiple messages — user, assistant, tool calls), round, exchange.

**Switched tool**:
One of Hercules's own MCP tools that is attached to every Session but works only in a **Turn** that
switches it on: `create_issue` (Allocate's commit Turn) and `write_artifact` (the Design summary and
PRD finalization Turns, with the switch carrying the Artifact's path). The switch lives on the Turn's
row in the Workflow database and goes off with the Turn. A call in any other Turn is refused
(ADR 0012).
_Avoid_: Per-Turn override (the Claude-era mechanism this replaced), enabled tool.

**Transcript**:
The durable, query-able record of a Session's conversation, projected live from the Harness's ACP
`session/update` notifications as each Turn runs: its **message runs**, its **tool calls**, and per
Turn a prompt, a plan and usage, each kept beside the agent's original update (ADR 0002, ADR 0003).
_Avoid_: Log, history, output.

**Message run**:
One unbroken stretch of the agent's reply, or of its reasoning, however many chunks it streamed in.
_Avoid_: Content block, message chunk.

**Tool call**:
One action the agent takes through a tool, from pending to completed or failed — a single entry in the
Transcript however often its status changes.
_Avoid_: Tool use, tool result.

**Chat**:
The user-facing embodiment of a **Session** and its **Transcript** on one surface — what the user
sees and types into. A Chat engine is built with a Workflow id and a **kind**; it observes only the
Turns of that kind's Session in that Workflow, and on construction it rediscovers any existing
Session for the pair (so reopening shows prior history and a follow-up resumes; ADR 0005). A host
(e.g. the Design Phase) embeds a Chat and layers its own orchestration on top. Distinct from a
Session: the Session is the Agent-level resumable conversation; the Chat is its on-screen surface.
_Avoid_: Conversation (the everyday word for what a Chat shows), Session (the Agent-level concept).

**Attended**:
Said of a **Turn** that has a human watching it — someone the agent can put a question to and who will
answer. Every **Session** carries the blocking `ask_user` tool, but only an attended Turn switches it on,
and the house rules steer the agent to it while it is on; an unattended Turn leaves it off and its calls are refused, since
a question that blocks with nobody there to answer wedges the Turn until it is torn down. The predicate is resolved per Turn rather than pinned on
the **Session**, and answered by the surface that drives the Turn, not by the Session's kind: the
**Chat**-backed kinds (Design, Allocate, TestChat) are attended, the behind-the-scenes Execute and
Validate runs are not, and an **Open Session** sheet attends the Execute or Validate Session it continues.
Attendedness also decides whether a Session's process is kept between Turns: an attended Turn's waits on
the idle timeout for the next, an unattended Turn's closes when it ends.
_Avoid_: Interactive (a property of the surface, not of who is watching), supervised, foreground,
headless (the negative, and it says "no UI" where this says "nobody watching").

**Decline**:
To dismiss an agent's question without answering it. A decline is not an empty answer: the blocked call
comes back error-flagged, telling the agent the user did not answer and must not be guessed for. It is
answer-then-stop, in that order — the call is answered first so the Harness records a complete
`tool_use`/`tool_result` pair, and the **Turn** is stopped after a short grace, because a model that
retries a failed call would otherwise put the same question straight back on screen. The user reaches it
by the question card's **Cancel** (this Session's Turn) or the toolbar's Stop (that, plus the Execute run
loop and every Validate Persona); the agent cannot tell the two apart. The declined Turn is shown as
stopped, which is what it is.
_Avoid_: Skip (it says the agent carries on without an answer, which is the guessing this exists to
prevent), dismiss the card (that is the UI moving, not the agent being told), reject, refuse.

**In flight**:
Said of a **Turn** from the moment it starts until its Harness has finished coming down — a Turn already
stopped and still unwinding included. Deliberately not the same question as running: a **Decline** clears
the running flag at once so the stop shows on screen, while the process behind it is still exiting.
Closing a Workflow window and quitting the app stop the agents and then wait on *this*, because waiting
on the running flag would be taking the UI's word for it and orphaning the Harness a moment later. The
wait is a bounded drain — a few seconds of polling, after which the app goes anyway — so a Harness that
won't come down delays a quit and can never prevent one.
_Avoid_: Running/busy (what the UI shows, cleared eagerly), pending, active, draining (that is the
waiting, not the state waited on).

**AgentMode**:
The tool surface a Session is granted, pinned at Session start. Hercules answers every one of the
**Harness**'s permission requests by it, at once and with no UI, and logs each decision. A `write`
Session (Execute) is allowed what it asks for. A `readOnly` Session (Design, Allocate, Validate) is
refused edits, deletes, moves and mode switches, may run only allowlisted commands (`gh`), and is
allowed the rest — reads, searches, and Hercules's own MCP tools. These MCP tools write outside the
worktree (e.g. Issues into the Workflow database), so they extend a `readOnly` Session without
breaking its worktree read-only guarantee. The guarantee holds only as far as the agent asks: the
user's agent setup is trusted, and an agent set never to ask isn't stopped (ADR 0011). Cannot change
across Turns within a Session.
_Avoid_: Permission level, scope, sandbox.

### Validate Phase

**Persona**:
A named code-review agent in the Validate Phase, defined by its own **Skill** — e.g. Code Quality,
Security; the set grows as Skills are added. Runs read-only against the Worktree at the user's
discretion (each started manually, none required), produces a **Summary**, and may propose Issues.
Each Persona shows as one node in the Validate graph with a ready/running/done lifecycle. A static
description, not a per-run headline, labels the node.
_Avoid_: Reviewer, review agent, bot, validator.

**Review**:
One Persona's pass over the Worktree and its durable record — at most one per (Workflow, Persona),
overwritten when the Persona is re-run. Carries the run's lifecycle status and its **Summary**.
_Avoid_: Run, pass, scan, audit.

**Summary**:
The prose output of a **Review** — the Persona's findings, surfaced on demand from its node. There
is no separate headline; a Review yields one Summary. The Persona hands it back through the
`submit_review` tool, never through its final message, and a Review whose Persona didn't call it fails.
_Avoid_: Headline, report, finding.

### Human-gated Issues

**HITL Issue**:
An Issue whose forward progress needs an explicit human decision rather than an Agent run. Its
status is one the Execute run loop refuses to auto-pick; it is resolved from the Execute DAG with a
positive control and a negative one. The negative always soft-deletes the Issue. Two kinds exist: a
**Proposed Issue** (from a Validate **Persona**) and a manual **Gate** (from Allocate).
_Avoid_: Blocked issue (reserve for an Issue waiting on its dependencies), approval.

**Proposed Issue**:
A **HITL Issue** a **Persona** creates during a **Review** to recommend a fix — status `proposed`,
with no dependencies and an Agent-assigned number. Approving it sets status `new` so the next Execute
run implements it; denying it soft-deletes it. A Persona proposes without asking.
_Avoid_: Suggested issue, draft, recommendation.

**Gate**:
A **HITL Issue** carved out in Allocate for work an Agent can't do (a manual step it must wait on).
The human marks it done — status goes straight to `done`, never running the Agent — which unblocks
its dependents; rejecting it soft-deletes it. Unlike a **Proposed Issue**, a Gate can be depended
upon. (Allocate-side; not built in the first Validate slice.)
_Avoid_: Manual issue, checkpoint, milestone.

## Flagged ambiguities

**"Agent" — the module vs the LLM participant.** The Swift module is called `Agent`, and the
LLM-side participant in a chat is also called "the agent" in everyday speech ("user/agent chat
conversation"). When precision matters, prefer **Harness** for the subprocess and **assistant**
for the LLM-side speaker in the Transcript; reserve capitalised **Agent** for the module.

**"Issue" — the Allocate Artifact vs a GitHub issue.** Hercules's own development tracks work as
GitHub issues (`ISSUES.md`). An Allocate **Issue** is a different thing: a row in a user Workflow's
database describing a unit of work on the *user's* repo. When precision matters, say "Allocate
Issue" for the Artifact and "GitHub issue" for the dev-process tickets.

## Example dialogue

> **Dev:** When a user kicks off a new chat, what happens?
>
> **Domain:** The app creates (or reuses) a Workflow. Inside that Workflow there's a Worktree —
> a git worktree the agent will operate against. The app calls into the Agent module to start a
> Session: it passes the prompt, the worktree URL, the AgentMode (read-only or write) and the
> Session's kind. The Agent looks up the Agent profile chosen for that kind's Phase, starts its
> command as the Harness, and speaks ACP to it: `initialize` and the capability check, then
> `session/new` with the worktree as cwd. The Session row records the agent's session id and the
> profile. Then the first Turn is one `session/prompt`; the agent's `session/update` notifications
> are projected into the Transcript as they arrive, and the Turn ends when the prompt returns.
>
> **Dev:** And when the user types a follow-up?
>
> **Domain:** That's a new Turn on the same Session: another `session/prompt` to the same Harness
> process, which is still running — unless the Chat sat idle long enough for it to close, in which
> case a fresh one reconnects the Session first. No Settings are re-read either way — the Session
> keeps the profile it started with. From the user's point of view it looks like one continuous
> chat, and from the agent's it is one.
>
> **Dev:** What if the same Workflow has multiple chat threads going at once?
>
> **Domain:** Multiple Sessions, same Worktree. Each Session has its own ID, its own Harness
> process and its own Transcript. They share the Worktree, so they can see each other's filesystem
> effects (if any are in write mode).
