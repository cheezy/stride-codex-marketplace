# Codex CLI hook research

This file keeps the evidence behind decisions in this port that depend on how
Codex CLI itself behaves. Each finding carries one of three labels:

- **measured**: seen in a running Codex CLI session, with the version named;
- **documented**: read in Codex's published documentation, which may lag or
  lead the installed release;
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
