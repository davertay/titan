# Recorded scripts

Scripts in this folder were recorded against real ACP adapters with the fake agent's
[record mode](../../../../../Sources/FakeACPAgent/README.md#record-mode). They keep the hand-written
scripts honest. `RecordingTests.everyRecordedScriptReplaysAgainstTheClient` replays each one against
the live client in CI, one Session with a Turn per recorded prompt, and fails if any Turn fails.

Recording is deliberate and never part of CI: it needs the adapter installed and logged in. Refresh a
script when an adapter releases, when the pinned ACP schema moves, or when the replay test fails
after a client change. That failure means the client now does something the adapter never saw.
Re-recording is how adapter drift gets caught. Compare the new script with the old one before
committing, and look for fields that were added, renamed or dropped.

| Script | Adapter | Install | Log in | Command after `--` |
| --- | --- | --- | --- | --- |
| `claude-agent-acp.json` | [`@agentclientprotocol/claude-agent-acp`](https://github.com/agentclientprotocol/claude-agent-acp) | `npm install -g @agentclientprotocol/claude-agent-acp` | `claude`, then `/login` | `claude-agent-acp` |
| `codex-acp.json` | [`agentclientprotocol/codex-acp`](https://github.com/agentclientprotocol/codex-acp) | `npm install -g @agentclientprotocol/codex-acp` | `codex login` | `codex-acp` |
| `opencode.json` | [OpenCode](https://opencode.ai) | `brew install opencode` | `opencode auth login`, or none for its free models | `opencode acp` |

## Recording a script

1. **Build the fake agent.**

   ```bash
   cd lib && swift build --product FakeACPAgent
   ```

   It lands in `lib/.build/debug/FakeACPAgent`. Use its absolute path below.

2. **Make a recording profile.** In Hercules's Settings, add an Agent profile:

   - **Command:** the fake agent's absolute path.
   - **Arguments**, one per row: `--record`, a capture directory such as
     `/tmp/hercules-captures/claude-agent-acp`, `--`, then the adapter's command from the table, one
     word per row (`opencode`, `acp`).
   - **Environment:** whatever the adapter's own profile sets. The recorder passes it on unchanged.

   Type the capture directory rather than copying it from a terminal: a wrapped line pastes a newline
   into the argument, and the captures land in a directory with that newline in its name.

   Connect the profile. Connecting starts the adapter through the recorder, so it writes a capture of its
   own, holding only `initialize`. Delete it, so the directory is empty before the real run.

3. **Record one Session.** Assign the recording profile to the Design Phase only, so that nothing else
   writes a capture. Open a throwaway repository and start a Workflow. Send a Design message that
   makes the agent read a file and ask you a design question, such as *"Read greet.sh and suggest one
   improvement"*, so the capture holds a tool call and a permission request. Answer the question and
   let the Turn finish. claude-agent-acp asks for permission before Hercules's `ask_user` tool runs,
   and Hercules grants it, so the question is where the permission request comes from. codex-acp
   reads files without asking and may answer without a question, so its script can have neither.
   If the agent reads a file from Hercules's Skill folder instead of the worktree, Hercules's MCP
   servers failed to start: look for a failed `mcp__hercules__startup` tool call in the capture.
   Then close the Workflow's window, which closes the Session. You should be left with one `.jsonl`
   capture that ends with `clientClosed` and `agentExited`. More than one means the agent was
   restarted mid-Session, so record again.

4. **Convert and scrub it.** The agent's side is kept verbatim, so it carries things that belong to
   whoever recorded: claude-agent-acp and codex-acp report the account's email in
   `_auth/status_update`, list every personal command and skill in `available_commands_update`, and
   name files by their path in the Workflow's worktree under `~/.hercules/workflows/`, not in the
   repository you opened. codex-acp also sets the Session's title in `session_info_update` to the
   whole first prompt, which names the Skill folder inside the app's build. The `jq` filter swaps
   the email, the worktree path and any other path under your home directory for placeholders, and
   trims each command list to a few built-ins. It takes the email from `git config`; pass the
   adapter's login email instead if it differs.

   ```bash
   lib/.build/debug/FakeACPAgent --convert /tmp/hercules-captures/claude-agent-acp/*.jsonl |
     jq --indent 2 --arg email "$(git config user.email)" --arg home "$HOME" \
       --arg worktree "$HOME/\\.hercules/workflows/[^/]+/worktree" '
       walk(
         if type == "object" and has("availableCommands")
         then .availableCommands |= map(select(.name == ("compact", "init", "model", "plan", "status")))
         elif type == "string"
         then gsub($email; "user@example.com") | gsub($worktree; "/path/to/worktree") | gsub($home; "/Users/user")
         else . end
       )' > lib/Tests/AgentTests/Fixtures/ACP/Recorded/claude-agent-acp.json
   ```

   Swap `claude-agent-acp` for the adapter's name in both paths, and name the Session's capture
   rather than `*.jsonl` if the connect's capture is still there. Other adapters may report other
   things, so check what each one sends and extend the filter.

5. **Review and replay.** Read the script: it holds everything the agent sent, including file
   contents from the throwaway repository. Search it for your name, email and home directory. Then
   replay it:

   ```bash
   cd lib && swift test --filter RecordingTests
   ```

6. **Clean up.** Set the Design Phase back to the adapter's own profile, and delete the recording
   profile and the captures.

## Recorded so far

- [x] `claude-agent-acp.json`: 0.81.2, recorded 2026-09-27, hand-edited 2026-11-10
- [x] `codex-acp.json`: 1.13.1, recorded 2026-09-27, hand-edited 2026-11-10
- [ ] `opencode.json`: not recorded yet. OpenCode 2.0.18 doesn't advertise
      `sessionCapabilities.additionalDirectories`, but Hercules no longer requires it (ADR 0013), so
      nothing blocks recording it.
- [ ] `grok.json`: not recorded yet. Grok runs as an ACP agent itself (`grok agent stdio`). Checked by
      hand on grok 2.0.15, 2026-12-09:
  - **Auth.** `initialize` advertises `cached_token` ("Cached token from ~/.grok/auth.json") and
    `grok.com` ("Sign in with Cursor"). It advertises no `xai.api_key`, even with `XAI_API_KEY` set.
    After `grok login`, `session/new` and a prompt succeed without an `authenticate` call, so Hercules
    doesn't call it, despite Grok's docs showing one.
  - **Capabilities.** It advertises `loadSession` and `sessionCapabilities.resume`, but not
    `additionalDirectories`. It takes `additionalDirectories` on `session/new` anyway: they show up as
    "Workspace Paths" in the model's context and as `workspacePaths` in
    `~/.grok/agent-host/sessions/<id>/meta.json`. The top-level `--add-dir` flag
    (`grok --add-dir <dir> agent stdio`) parses but has no effect on an ACP session.
  - **Client capabilities.** Hercules advertises no fs or terminal capabilities, and Grok copes.
    It reads, writes and runs commands with its own tools, and never sends `fs/*` or `terminal/*`.
    It asks `session/request_permission` before running a command or editing a file, but not before
    reading one.
  - **Notifications.** It also sends its own `_x.ai/*` notifications, which the client ignores.

### Hand edits

A recording is the agent's side verbatim, so an edit made by hand is noted here until the script is
next re-recorded.

- **2026-11-10, both scripts.** `ask_user` moved from a server of its own onto `hercules` (ADR 0014).
  The old server's name was replaced wherever the agent repeats it: the tool titles and `mcpServer`
  name in `claude-agent-acp.json`, which now read `mcp__hercules__ask_user`, and the house-rules
  sentence codex-acp echoes in its Session title. Nothing else changed.
