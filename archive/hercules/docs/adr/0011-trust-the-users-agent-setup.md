---
status: accepted
---

# Trust the user's agent setup

The user's agent setup is trusted. Hercules doesn't override how an agent is configured — its
settings, its own permission rules, its modes — and handles only what ACP hands it. For permissions
that means answering each `session/request_permission` the agent sends, at once and by a fixed policy,
with no UI. Whatever the agent decides without asking is its own, and its user's, business.

## Why

Under the Claude CLI, Hercules enforced read-only Sessions by rewriting the agent's configuration: an
`--allowedTools` list, `--setting-sources` flags, and a per-Workflow "trust repository settings"
opt-in to widen them. That only worked because Hercules knew one agent's flags, and even then the
user's own allowlist leaked through (ADR 0008's side-finding). Over ACP
([ADR 0009](0009-adopt-the-agent-client-protocol.md)) the agent is whatever the user's Agent profile
starts; there is no portable way to rewrite its configuration, and trying would put Hercules in a fight
with the agent's own settings. The protocol does give the client one lever everywhere: the agent asks,
and the client answers.

Answering by policy rather than by prompt is what lets background runs finish. Execute, Validate's
Personas and Design's unattended Turns have nobody watching; a permission request shown to no one
would stall the Turn forever.

## The policy

A Session's **AgentMode** picks the answer, from the tool call alone:

- **`write`** (Execute) is allowed what it asks for.
- **`readOnly`** (Design, Allocate, Validate) is refused edits, deletes and moves — and mode switches,
  which could take it somewhere it no longer asks. It may run only allowlisted commands, starting with
  `gh` so Design and the Personas can still look up GitHub context. Everything else — reads, searches,
  fetches, and Hercules's own MCP tools, whatever kind the agent gives them — is allowed.

A command is allowlisted only when Hercules can read it from the tool call and it runs one allowlisted
program and nothing else: a command line that chains, pipes, redirects or substitutes is refused, as is
an `execute` request that doesn't spell out its command. The command is read from the raw input, or,
when that has none, from a title that is the command in backticks — the only place Cursor's agent puts
it — with each escaped backtick inside read back as a backtick.

The answer picks the agent's "once" option for the verdict, falling back to its "always" option. An
agent that offers no option for the verdict is answered `cancelled`. Either way no request is left
waiting.

Every decision is logged to the unified log (subsystem `com.kerador.hercules`, category
`permissions`) with the Session, the tool call, the kind of request and the answer.

## Consequences

- **An agent that never asks bypasses the read-only policy.** A user whose agent is set to run
  without asking — a bypass mode, a broad allowlist of its own — gets that behaviour in read-only
  Sessions too. Accepted: it is their setup, and Hercules has no portable way to stop it.
- **An allowlisted program is trusted with everything it can do.** `gh` can write to GitHub as well as
  read it. The read-only guarantee is about the worktree, and `gh` reaches only what the user's own
  GitHub login allows.
- **The command check is conservative.** It refuses harmless command lines it can't vouch for, such as
  `gh issue view 3 | head`. The agent sees a refusal and can try again more simply.
- **No permission UI.** Showing requests as cards in a Chat is deferred; the log is where decisions
  are seen for now.
- **The per-Workflow trust opt-in is gone.** With no configuration left to widen, there is nothing for
  it to do.
