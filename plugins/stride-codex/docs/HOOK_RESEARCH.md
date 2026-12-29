# Codex CLI hook research

This file keeps the evidence behind decisions in this port that depend on how
Codex CLI itself behaves. Each finding carries one of four labels:

- **measured**: seen in a running Codex CLI session, with the version named;
- **documented**: read in Codex's published documentation, which may lag or
  lead the installed release;
- **source**: read in Codex's published source code at a named release tag,
  so true of that release as far as it was read correctly, but not seen running;
- **unmeasured**: neither observed nor settled by the documentation. An
  unmeasured result is a question, never a fact, and nothing here is built on
  one.

## W2594: is the turn handed back during a custom-agent call, and are running agents in the `Stop` input?

Recorded 2026-11-03 for stride's W2254 and W2255, which both shipped in stride
1.81.0 and both depend on host behaviour that stride observed only on Claude
Code. The porting guide asks each port to establish that behaviour on its own
runtime before porting either.

### Method

- **Codex CLI version: not installed.** No `codex` binary was on the machine
  where this was done, so nothing below is measured.
- The Codex documentation was read on 2026-11-03. Its old addresses,
  `developers.openai.com/codex/hooks` and `developers.openai.com/codex/subagents`,
  now redirect to:
  - <https://learn.chatgpt.com/docs/hooks>
  - <https://learn.chatgpt.com/docs/agent-configuration/subagents>
- Neither page names a Codex version or a date. The hooks page warns that the
  schemas on its linked `main` branch may hold fields the current release does
  not have.

### Question 1: does invoking `task-explorer` let the main agent keep working?

Label: **unmeasured**. The subagents page says Codex spawns agents in
parallel, and that when many are running it waits until every requested
result is available before it returns one consolidated response. It also mentions
switching between agent threads with `/subagents` while they run, and active
subagents shown above the composer when the background-agent UI is present.
That reads as more than one thread being alive at a time. It does not say
whether the agent that made the call gets its turn back before the result
arrives, and that is the only thing W2254 needs. Without a session to watch,
the question stays open.

### Question 2: does the `Stop` hook input list agents that are still running?

Label: **documented** (no such field). The hooks page lists the `Stop` input
as the common fields (`session_id`, `transcript_path`, `cwd`, `hook_event_name`, `model`), plus
`turn_id`, `stop_hook_active` and `last_assistant_message`, and it also
mentions `permission_mode`. None of them names an agent. Agent fields
(`agent_id`, `agent_type`) appear only on the `SubagentStart` and
`SubagentStop` events, one subagent per event. The page's only use of
"background" is the `async` setting for running a hook command without
waiting for it, which is configuration, not input.

Whether a live `Stop` payload carries an undocumented field, the way Claude
Code's `background_tasks` turned out to, is **unmeasured**.

**Later note (W3389, 2026-12-26).** `agent_id` and `agent_type` are no longer
only on those two events: in `rust-v0.180.0` the tool, permission and model
request events of a spawned subagent carry them too. `Stop` still names no agent.

### Decisions

- **W2254: not applicable.** Nothing shows that a `task-explorer` call hands
  the turn back early, so the explorer phase of `stride-subagent-workflow` tells
  the orchestrator to wait for the explorer's summary, and stride's
  read-while-it-runs instruction stays out of this port: telling the agent to
  work during a call that may never release the turn asks for the impossible.
- **W2255: not applicable.** Neither the gate script nor its registration
  changes (`hooks/stride-stop-gate.sh`, `hooks/hooks.json`), so no hook needs
  re-approving. stride's permit and its time bound key on a running-agent
  list in the `Stop` input, and the documented input has none. A marker written from `SubagentStart` and removed on
  `SubagentStop` could stand in for it, but that is a new mechanism stride does
  not have, not a port, and it is not built here.

### Look again when

Once Codex CLI is installed somewhere it can run, set up a scratch project
whose `Stop` and `SubagentStart` hooks each append the **names** of their input
fields to a log (`jq -c keys`, never the whole input), then make one
`task-explorer` call. That settles both questions. Hook inputs carry session
ids, transcript and working-directory paths, the last assistant message and
possibly an agent's description, all of which can identify the user or carry
task text, so keep that log outside any repository, delete it when done, and
write into this file only field names, their types and whether they were
present, never a value. Then:

- if the main agent acts before the explorer's result arrives, revisit W2254;
- if the `Stop` input names a running agent, revisit W2255, matching agent
  types as exact whole strings and never echoing an agent's description. A
  permit must fail closed: when the running-agent state, or the time the wait
  began, cannot be read or recorded, the gate blocks as it does today. A marker
  kept from `SubagentStart` and `SubagentStop` would also need a time bound,
  because a subagent that crashes never sends its `SubagentStop` and a stale
  marker would otherwise permit every later stop.

Record the Codex version and the date beside the result.

---

## Addendum (W3007): how continuous mode waits on Codex CLI — unmeasured

stride 1.90.0 added continuous mode: when the Ready column is empty, or a
completed task is waiting for human review, the agent waits for more work
instead of stopping. The waiting is done by `hooks/stride-wait.sh`, which polls
the server without spending model turns. The porting guide
(`stride/docs/PORTING-continuous-mode.md`) asks each port to use the host's own
way of waiting: a background command that wakes the agent when it exits, if
the host has one; otherwise the script in the foreground, run again after each
`no task yet` or `no decision yet`. It also warns never to make the wait window
longer than the host's command time limit. This addendum records which way
this port uses, and why.

### CLI version: unmeasured

**Codex CLI version: not installed.** No `codex` binary was on the machine
where this was written, so no wait was timed against Codex's shell tool, and the
manual test the task names (explore the host's command time limit with the wait
window) could not be run. Nothing below is a runtime observation.

### What this repository records

- **A stop hook: yes** (documented). `hooks/hooks.json` registers `Stop` to
  `hooks/stride-stop-gate.sh`, which refuses with a `{"decision":"block"}`
  document on stdout. So the porting guide's waiting record and terminal state 5
  apply here.
- **A background command that wakes the agent: not recorded** (unmeasured).
  Nothing here, or in the documentation read for W2594 above, describes a shell
  command that runs in the background and wakes the agent when it exits.
- **The shell tool's time limit: not recorded** (unmeasured). The only timeouts
  recorded here are hook budgets (the `timeout` of each entry in
  `hooks/hooks.json`), not the limit on a command the agent runs.
- **Whether `CODEX_SESSION_ID` reaches the agent's shell: not recorded**
  (unmeasured). The claim hook reads the hook payload's `session_id` first; the
  continuous-mode writers run in the agent's shell and never see a payload.

### Decisions

- **The wait runs in the foreground** through the agent's shell tool, and the
  agent runs it again after each `no task yet` or `no decision yet`
  (`skills/stride-workflow/optional-continuous-mode.md` § The Wait Loop). Each
  window costs one model turn and nothing in between, which is what the porting
  guide allows when the host has no background wake-up.
- **The window default is 90 seconds, set in the script itself**
  (`STRIDE_WAIT_WINDOW_S`; stride's default is 540). One window plus one request
  (`STRIDE_WAIT_MAX_TIME_S`, 15 seconds) is at most about 105 seconds, which
  stays under a two-minute command limit if Codex CLI has one. Setting it in the
  script means the agent never has to type the variable for the default to hold.
  Every output line and exit code is stride's byte for byte. If the shell tool
  returns without a line, the skill halves the window once and then stops.
- **No activation-marker refresh.** Stride's script refreshes
  `.stride/.orchestrator_active` on every poll; this port has no activation
  marker and no skill gate, so the script never reads or writes that file. In a
  checkout another Stride plugin also uses, the marker is that plugin's.
- **The waiting record is written before every foreground run**, because a turn
  can still end between two windows or when the host kills a run, and the Stop
  gate would otherwise answer it with a `block`.
- **Session ids.** The helper and the waiting record carry `CODEX_SESSION_ID`,
  else `CLAUDE_SESSION_ID`, when it is identifier-shaped, else `unknown`. The
  gate reads the Stop payload's `session_id`, else the same two variables. When
  the writers recorded `unknown`, the gate's `unknown` rule (a waiting record at
  most 900 seconds old) is the path that applies.
- **`stop` removes the loop-state file instead of writing a halt record**, as in
  stride-gemini and stride-copilot: this gate has no terminal-state records
  (stride's states 3 and 4), and with no loop state and no held claim it permits
  a turn end. A held claim is still caught through `.stride/.claim-state.json`.
- **No command.** Codex CLI has no native command files, so the mode is turned
  on only by the user's own words or `STRIDE_CONTINUOUS=1`.

**Re-measure** when a Codex CLI can be run, in a throwaway project with a test
board and no real credentials:

1. Run `STRIDE_WAIT_WINDOW_S=300 bash hooks/stride-wait.sh ready` against an
   empty Ready column through the agent's shell tool, time it, and note whether
   the call returns, is killed, or is detached. Then set the default to the
   longest window that returned, minus the 15-second request timeout. If the
   host limit is shorter than 105 seconds, lower `STRIDE_WAIT_WINDOW_S` until a
   window returns.
2. Check whether the shell tool can start a command in the background and wake
   the agent when it exits. If it can, switch the wait loop to that and drop the
   per-window model turn.
3. Check whether `printenv CODEX_SESSION_ID` prints a value in the agent's
   shell, and whether it equals the Stop payload's `session_id`.
4. Run the end-to-end check: ask the agent to work continuously with an empty
   Ready column, add a task, and confirm the agent claims it without user input;
   then complete a `needs_review` task, approve it on the board, and confirm the
   loop carries on.

Record the Codex version and the date beside the result.

---

## W3389: what starts and ends a wait for the user

Recorded 2026-12-26 for the waiting signal, a port of stride W3378: the hooks
tell Stride when Codex asks the user something and when the agent goes on. The
porting guide asks a port to find out which events its runtime has and never to
guess a start.

### Method

- **Codex CLI version: not installed.** No `codex` binary was on the machine
  where this was done, so nothing below is **measured**, and no approval prompt
  was opened under any approval setting.
- Everything below is labelled **source** unless it says otherwise, and was read
  at tag `rust-v0.180.0`, released 2026-12-23. The hooks page,
  <https://learn.chatgpt.com/docs/hooks>, was read on 2026-12-26.
- Which release first had an event was read in the same source at a number of
  tags from 0.130.0 to 0.180.0.
- The hook suite's Test Group 52 runs the hooks with input written from these
  schemas. It shows what the hooks do with such input, not that Codex sends it.

### What starts a wait

| What Codex does | Event | Kind |
|---|---|---|
| Asks for an approval (a command, a patch, an MCP tool, the network) | `PermissionRequest` | `permission` |
| Asks a question with `request_user_input` | `PreToolUse` with that `tool_name` | `question` |
| Ends the main agent's turn while a task is claimed (W3407) | `Stop`, 15 seconds later | `question` |

- `PermissionRequest` runs before the prompt is shown. A hook that prints nothing
  leaves the prompt as it is; printing a decision would answer it, so ours prints
  nothing.
- It does not run for a call that a rule allows or forbids outright.
- **It also runs when nobody is asked**: before the automatic reviewer looks at
  the request, and before Codex finds that the user already approved it for the
  session. Its input does not say so. The report waits one second, which hides a
  remembered approval of a quick command; a longer one shows as a wait until the
  agent goes on.
- `request_user_input` blocks until it is answered and has no
  `PermissionRequest`. `request_user_input_async` and
  `send_message_to_user_async` return at once, so they start no wait; that is why
  the matcher is the exact name.

### What ends a wait

Codex has no event for the answer itself.

| What happened | The next event of the agent that asked |
|---|---|
| Yes | `PostToolUse` if the tool succeeds, then `PreModelRequest` |
| No, and the agent may go on | `PreModelRequest`; no `PostToolUse` |
| The question is answered or dismissed | `PreModelRequest` |
| The user stops the turn (main agent) | `Interrupt` |
| The turn ends | `Stop`, or `SubagentStop` for a subagent |
| The session closes | `SessionEnd` |

- **`PreModelRequest` is the main end.** It runs before each model request, once
  every tool call of the last response is done, so it cannot come while a prompt
  of that response is open. It is in the source from 0.164.0 on and not in
  0.163.0. An older version ignores the unknown event, so there a wait lasts
  until one of the other events.
- Its input has a `kind`. Only `sampling` is the agent going on; the two
  compaction kinds are ignored.
- **Whose request it is.** A spawned subagent's carries `agent_id`. The automatic
  reviewer and Codex's other internal agents carry none, but their `thread_id`
  differs from `session_id`, and the main agent's is equal to it. So a request
  with no `agent_id` ends the main agent's wait only when the two are equal.
- `PostToolUse` ends nothing: it does not run after a no, and another call of the
  same agent, or a subagent's, can finish while the prompt is open.
- `UserPromptSubmit` ends nothing: its input has no `thread_id`, so it cannot be
  told from one of an internal agent, and a prompt of the user's is followed by a
  `PreModelRequest`.
- `Stop` with no `agent_id` is the main agent's. A spawned subagent runs
  `SubagentStop`; the automatic reviewer and the other internal subagents run
  neither (`run_turn_stop_hooks` returns first); and the memory worker's `Stop`
  skips the hooks of a user, a project and a plugin
  (`runs_for_memory_consolidation`).
- `Interrupt` and `SessionEnd` run for the main agent only, and Codex cuts their
  timeout to 3 seconds. A version that does not know an event ignores it.

### The end of a turn (W3407)

Read on 2026-12-29 in the same source at `rust-v0.180.0`; also not measured. A
turn that ends with a question in plain text runs no event but `Stop`, so `Stop`
starts a wait, whatever the message says. The hook never reads that message.

- **A refused stop.** The Stop gate and the waiting hook run side by side
  (`hooks/src/engine/dispatcher.rs`). A refusal continues the same turn
  (`core/src/session/turn.rs`), so a `PreModelRequest` follows. The hook also
  compares the gate's counter, for an agent that thinks longer than 15 seconds
  before that request.
- **Subagents.** The `Stop` input has no list of the ones still working
  (`hooks/src/schema.rs`). A `PreModelRequest` with an `agent_id` says that one
  works and its `SubagentStop` that it is done. A subagent that is interrupted,
  or whose turn fails, runs no `SubagentStop`, so it counts as working until it
  runs again and stops, `SessionEnd`, the completion or the next claim.
- **A subagent that is done does not start its parent.** Its result is queued
  with `trigger_turn` false (`core/src/agent/control/completion.rs`), so with the
  turn over the agent waits for the user. An option under development,
  `wake_on_agent_messages`, would start it; that turn's `PreModelRequest` then
  ends the wait.
- **A background command** keeps the wait back. `Stop` does not list one, but
  the two tool hooks show it: `PreToolUse` runs before each `exec_command`, and
  `PostToolUse`, with the same `tool_use_id`, not while the process still runs
  (`post_tool_use_response` in `core/src/tools/context.rs` is then empty). It
  runs when a later poll of the agent finds the command over
  (`core/src/tools/handlers/unified_exec/write_stdin.rs`). So a command with a
  `PreToolUse` and no `PostToolUse` counts as running. A command that was
  refused, that could not start, that an interrupted turn cut off, or that ended
  without a poll has no `PostToolUse` either; the hooks cannot tell those apart
  and send nothing.
- **Two commands are told by their text.** A patch applied with `exec_command`
  runs `PreToolUse` as `Bash`, but its `PostToolUse` names `apply_patch` and
  another `tool_use_id`, so it is not noted. A shell that puts a program in the
  background with `&` ends while the program runs on, so a command with a line
  that ends in `&` counts as running until the claim or the session ends. A
  program left behind in another way is not seen.
- **Turns that start by themselves.** An active goal goes on as soon as the
  thread is idle, inside the 15 seconds. An automation of the app or another
  client can start one later; no hook can foresee it.
- **Before 0.164.0** nothing would end this wait, since `PreModelRequest` is
  missing. The hook starts one only after it has seen that event under the claim.
- **A turn that ends in an error** or at a usage limit skips `Stop`.
- A hook's background process outlives it: Codex ends the group only when the
  hook runs into its timeout (`hooks/src/engine/command_runner.rs`).

### What stays undetected

- **A wait that nobody had to answer**, as above, cannot be told from a real one.
- **How long the user took.** After a yes the wait ends when the approved tool is
  done, not when the user said yes.
- **A subagent stopped at its prompt** has no event: no `Interrupt`, no
  `PreModelRequest`. Its record stays until that subagent goes on, the session
  closes, the task completes or the next claim.
- **A prompt of a command that runs on in the background** can open while the
  agent goes on, so that agent's next model request ends the wait too early.
- **Not reported at all:** a form that an MCP server opens (elicitation), and the
  asynchronous question tools.
- **After a turn** the hooks cannot tell a question from a report, a command
  that runs from one that was refused or ended unseen, or a subagent that works
  from one that was interrupted or failed.
- **Two sessions in one project directory** share the record of the main agent.

### The hooks file's top-level keys

From 0.140.0 on Codex refuses a hooks file with a top-level key it does not
know. `hooks` is known in every one of these versions and `description` from
0.143.0 on. `hooks/hooks.json` had its notes under `_comment`, so these versions
refused the whole file; the notes are now its `description`. A file with `hooks`
alone would also load in 0.140, 0.141 and 0.142. The notes stay because they are
what a reader of the file needs beside the handlers, and an update to 0.143.0 or
later ends the problem.

### Look again when

Once Codex CLI is installed somewhere it can run, in a scratch project with a
claimed task on a test server:

1. Check that the plugin's hooks are listed and ask to be trusted.
2. Under each approval setting, with the automatic reviewer on and off, open a
   prompt and answer it with yes, yes for the session, no, and stop. Note which
   events ran, with `jq -c '[.hook_event_name, .kind, (.agent_id != null)]'`.
   Never keep the whole input: it holds the command and the prompt.
3. Do the same for a question in Plan mode and for a prompt of a subagent.
4. Compare the start and end on the agent's card with what was on the screen.
5. End a turn with a question in plain text, once with nothing running, once with
   a subagent at work and once with a background command, and compare again.

Record the Codex version and the date beside the result.
