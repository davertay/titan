# FakeACPAgent

A stand-in ACP agent for tests. It replays a scripted JSON-RPC exchange over stdin and stdout, so
code that talks to an agent can be tested over real stdio without a real agent, a network or an
account.

```bash
FakeACPAgent --script path/to/script.json [--pids path/to/pids]
```

It also has a maintainer-only [record mode](#record-mode) that captures a real agent's exchange and
converts it into a script.

With `--pids`, each start appends its process id to that file, one line per start, so a test can tell
whether the process is still running.

The test target depends on this executable, so `swift test` builds it next to the test bundle's
resources (`Bundle.module.bundleURL.deletingLastPathComponent()`). The scripts the ACP tests use live
in `lib/Tests/ACPTests/Scripts/`.

## Script format

A script describes the **wire**, not the code under test: the messages the agent expects to read and
the ones it writes back, in order. Anything a real agent would do on the wire can be scripted, and
nothing about how the client is built needs to be known.

```json
{
  "description": "Optional. What the exchange is for; ignored by the agent.",
  "steps": [
    { "expectRequest": { "method": "initialize", "params": { "protocolVersion": 1 } } },
    { "respond": { "to": "initialize", "result": { "protocolVersion": 1 } } }
  ]
}
```

`steps` run one at a time, top to bottom. Each step is an object with exactly one key, naming its
kind.

### Several launches

A client that starts the agent more than once on the same script — reconnecting after a crash, say —
uses `launches` instead of `steps`: one array of steps per start, in order.

```json
{
  "launches": [
    [{ "expectRequest": { "method": "initialize" } }, { "exit": { "status": 1 } }],
    [{ "expectRequest": { "method": "initialize" } }, { "respond": { "to": "initialize", "result": {} } }]
  ]
}
```

The agent counts its starts in a file beside the script (`<script>.launches`), so each script
should be used by one test. A start beyond the last launch is a mismatch.

### Reading from the client

Each `expect…` step reads the next message and checks it. Blank lines are skipped.

| Step | Matches |
| --- | --- |
| `{"expectRequest": {"method": M, "params": P}}` | A request (it has an `id`) for method `M`. Its ID is remembered for `respond`. |
| `{"expectNotification": {"method": M, "params": P}}` | A notification (no `id`) for method `M`. |
| `{"expectResponse": {"id": I, "result": R}}` | The client's answer to the agent's request `I`. Use `"error": E` instead of `"result"` to expect an error answer. |

`params`, `result` and `error` are **patterns**, and each is optional; leaving one out matches
anything. A pattern matches when:

- **objects** contain at least the pattern's members, each matching in turn, so fields a test doesn't
  care about can be left out. A `null` member matches a member that's absent as well as one that's
  `null`, so a pattern can say a field is left out;
- **arrays** have the same length and match element by element;
- **numbers** are equal in value (`1` matches `1.0`);
- anything else is exactly equal.

### Writing to the client

| Step | Writes |
| --- | --- |
| `{"respond": {"to": M, "result": R}}` | The response to the latest request received for method `M`, with its ID. Use `"error": {"code": C, "message": S}` instead of `"result"` to fail it. |
| `{"notify": {"method": M, "params": P}}` | A notification. |
| `{"request": {"id": I, "method": M, "params": P}}` | A request to the client, such as `session/request_permission`. The script picks the ID; answer it with `expectResponse`. |
| `{"sendRaw": "text"}` | `text` as a line, verbatim, e.g. to send something that isn't JSON-RPC. |

Request IDs the *client* chooses never appear in a script: `respond` refers to the request by method.

### Misbehaving

| Step | Behaviour |
| --- | --- |
| `{"exit": {"status": N, "stderr": "text"}}` | Crash: writes `stderr` (optional) and exits with status `N` straight away, whatever is outstanding. |
| `{"hang": {}}` | Hang: stops responding. It keeps reading and ignoring input, doesn't exit when its input closes, and stays alive until it is killed. Steps after it never run. |

**Ignoring cancel** needs no special step: expect the `session/cancel` notification and carry on
without answering the prompt it cancels.

```json
{ "expectRequest": { "method": "session/prompt" } },
{ "expectNotification": { "method": "session/cancel" } },
{ "notify": { "method": "session/update", "params": { "…": "still working" } } }
```

## Ending and failure

When the last step has run, the agent waits for its input to close and exits `0`, as a well-behaved
agent does when the client hangs up. A message arriving after the last step is a mismatch.

| Exit status | Meaning |
| --- | --- |
| `0` | The script ran to the end and the client closed the agent's input. |
| `2` | Mismatch: a message didn't match its `expect…` step, arrived after the script ended, or the input closed while a step was waiting; or the agent was started more times than the script has launches. The details go to stderr. |
| `64` | Bad usage or an invalid script. The details go to stderr. |
| Anything else | An `exit` step. |

A mismatch ends the agent, so the client sees the agent exit. Write scripts so that every expectation
the test cares about is followed by something observable, such as a response or a notification.

## Record mode

Record mode is for maintainers only; nothing in CI runs it against a real agent. It captures a real
exchange between Hercules and an ACP agent, and `--convert` turns captures into a script in the
format above. Re-recording against the tested adapters is how drift gets caught. The steps for each
adapter are in [`lib/Tests/AgentTests/Fixtures/ACP/Recorded/README.md`](../../Tests/AgentTests/Fixtures/ACP/Recorded/README.md).

```bash
FakeACPAgent --record <directory> -- <command> [<argument>…]
FakeACPAgent --convert <capture>… > script.json
```

`--record` starts `<command>` (a path, or a name looked up on `PATH`) with the environment it was
given. It passes every line between the client and the agent through unchanged, and forwards the
agent's stderr. It exits with the agent's status. Point an Agent profile's command at the fake agent
and put the real command after `--` in its arguments, and Hercules records without knowing it.

### Capture format

Each start writes its own capture, `<directory>/<UTC start time>-<pid>.jsonl`, so captures sort in
the order they started. The capture has one record per line, written as it happens, so a recording
cut short keeps everything before the cut. Each record is an object with exactly one key, naming
its kind.

| Record | Written when |
| --- | --- |
| `{"recording": {"command": [...], "started": "<ISO 8601>"}}` | First, once: the agent's command line and the start time. |
| `{"client": message}` | The client wrote a JSON line. |
| `{"clientRaw": "text"}` | The client wrote a line that isn't JSON. |
| `{"agent": message}` | The agent wrote a JSON line. |
| `{"agentRaw": "text"}` | The agent wrote a line that isn't JSON. |
| `{"clientClosed": {}}` | The client closed the agent's input. |
| `{"agentExited": {"status": N}}` | The agent exited; a signal is recorded as `128 + N`. |

Blank lines aren't recorded.

### Converting

`--convert` writes the script to stdout: `steps` for one capture, `launches` for several, one per
capture in the order given. Its `description` names the agent (from `initialize`'s `agentInfo`) and
when it was recorded.

- **The agent's side is kept verbatim.** Its responses become `respond` steps, its notifications
  `notify` steps and its requests `request` steps, with their params and results as recorded. A line
  that isn't JSON-RPC becomes `sendRaw`.
- **The client's side is matched by method only.** Requests become `expectRequest` and notifications
  `expectNotification` with no `params`, and answers to the agent's requests become `expectResponse`
  by ID. Worktree paths, prompts, request IDs and the prompt preamble all differ between runs, so
  the script replays against whatever the client sends as long as the order holds.
- **Exits.** An agent that exits after the client closed its input needs no step, because the fake
  agent does that anyway. An agent that exits first becomes an `exit` step with its status.

A capture that a script can't replay fails with status `64`. That happens when the client wrote a
line that isn't JSON, or when the agent answered an earlier request for a method after a later one,
because `respond` only answers the latest.

Captures hold whatever passed over the wire: file contents, paths and prompts. Record in a
throwaway repository, and read the converted script before checking it in.
