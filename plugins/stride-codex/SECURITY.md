# Security Model

This document describes what the **stride-codex** plugin does at runtime, for a
reviewer deciding whether to install it. Every claim is backed by the plugin's
own code: [`hooks/stride-hook.sh`](hooks/stride-hook.sh),
[`hooks/stride-stop-gate.sh`](hooks/stride-stop-gate.sh),
[`hooks/stride-wait.sh`](hooks/stride-wait.sh) and
[`hooks/hooks.json`](hooks/hooks.json). This port ships bash hooks only.

## Trust boundary

- **What runs on your machine:** the hook scripts above, and the shell commands
  **you** write in your project's `.stride.md`, which the agent runs itself. The
  hooks execute no `.stride.md` section.
- **Where your secret lives:** `.stride_auth.md`, a project-local file you
  create and never commit. The hooks read its `API URL` and `API Token` lines
  and never print or log the token.
- **Where requests go:** only to the API URL in `.stride_auth.md`, apart from
  `check-plugin-current.sh`, which reads the published plugin's version without
  the token.

## Rules for every request with the token

- **The address and the token come from `.stride_auth.md` together.** If either
  is missing, or holds a character that does not belong in it, nothing is sent.
- **The address must be `https`.** Plain `http` is accepted only for `localhost`
  and `127.0.0.1`, spelled exactly so, and such a request does not go through a
  proxy set in your environment.
- **The hooks and scripts never put the token in curl's arguments**, which other
  programs on the computer can read: curl gets it on standard input (`-H @-`).
- **Your curl settings file is ignored** (`curl -q`), and every request has a
  time limit.
- **Redirects are not followed**, so the token cannot be carried elsewhere.
- **The diff is uploaded by a command, not by a hook.** The `## after_doing`
  block in `stride-completing-tasks` that uploads it takes the address and the
  token from its environment. It checks the address by the rule above, and
  passes the diff in a temporary file only you can read, deleted afterwards. A
  block you copied from an older version does neither: copy it again.
- **The curl commands the skills give the agent** keep the token and the body
  out of curl's arguments too (`-H @<(…)`, `-d @<(…)`), use `-q` and have a time
  limit. They do not check the address: they send to the one the agent read from
  `.stride_auth.md`, through a proxy if your environment sets one.

## The claim heartbeat

While a task is claimed, `hooks/stride-hook.sh heartbeat` (before every tool
call Codex hooks) and `heartbeat-post` (after it) post at most once a minute.

- **Request:** `POST /api/tasks/<id>/activity` with `Content-Type:
  application/json`, `User-Agent: curl/8.0 (stride-heartbeat)`,
  `Authorization: Bearer <token>` and the body
  `{"claim_id":<n>,"agent_name":"<agent>","events":[{"step":"heartbeat"}],"client":{"plugin":"stride-codex","version":"<v>"}}`.
  `<id>` and `<n>` are digits; `agent_name` is left out unless it is at most
  255 characters of `A-Z a-z 0-9 space . _ : ( ) / + -`; `client` is left out
  unless the version is at most 40 characters of `A-Z a-z 0-9 . + -`.
- **Never sent:** the tool input (the heartbeat never reads the hook's stdin,
  which carries it), hook output, task text, file contents or diffs.
- **Hosts:** the `.stride_auth.md` API URL only, and only when it is `https`, or
  plain `http` to exactly `localhost` or `127.0.0.1` with an optional port and
  path. Anything else sends nothing, because the token rides in every
  heartbeat. curl is limited to `--proto '=http,https'`.
- **Limits:** a background post with a 2-second connect and total timeout; the
  hook always exits 0 and never blocks, slows or fails a tool call.
- **Local files:** `.stride/.heartbeat-claim` (task id, claim id, agent name,
  written from the claim's own response), `.stride/.heartbeat-last` (a
  timestamp), `.stride/.heartbeat-stopped`, `.stride/.heartbeat-notice`,
  `.stride/.heartbeat-404`, and `.stride/heartbeat.log`, which holds fixed
  fields only: task id, HTTP status, curl exit code and a server error code of
  `[a-z_]{1,40}`. Never the token, a header or a response body.
- **What reaches the model:** after a 409 with `claim_released`,
  `claim_expired` or `not_claim_holder`, the next `PostToolUse` prints one fixed
  line, `this task is no longer yours - stop and run the next-task step`, as
  `additionalContext` and `systemMessage`. Nothing from the server's response
  is ever added to it, and it carries no decision, so it blocks nothing.
  A claim whose command output holds no usable reply prints another fixed line
  the same way, saying that the hook could not save a claim id and how to
  repair it. It quotes no output, token or URL. The output is untrusted: an
  object inside a cut-off reply or a task's own text is never taken for the
  reply, and only a positive whole number is written as the claim id.
- **Opt-out:** `STRIDE_LIVE_REPORTING` set to `0`, `false`, `off` or `no`, or a
  `live_reporting: off` line in `.stride.md` outside a code fence, sends
  nothing.

## The session signal

While no task is claimed, the same `heartbeat` and `heartbeat-post` phases post
a session signal at most once a minute (W3262, a port of stride W3261).

- **Request:** `POST /api/agent_sessions/signal` with the heartbeat's headers,
  hosts, token handling and limits, and the body
  `{"session_key":"<64 hex>","agent_name":"<agent>","client":{"plugin":"stride-codex","version":"<v>"}}`.
- **Only the SHA-256 of the session id leaves the machine.** `session_key` is
  the lowercase hex SHA-256 of Codex's `session_id`; the raw id is never sent
  and never written to disk. The `Bash` pre and post hooks read `session_id`
  and nothing else from their input (which also carries the tool input, so
  possibly a token); the heartbeat phases still never read stdin.
- **Never sent:** the raw session id, the tool input, hook output, task text,
  file contents or diffs.
- **Local files:** `.stride/.session-key` (the hash only),
  `.stride/.heartbeat-completed` (the task id and claim id of the last
  successful completion), `.stride/.session-signal-last` (a timestamp) and
  `.stride/.session-signal-404`. Log lines start `signal` and carry fixed
  fields only; never the key, the token, a header or a response body.
- **What reaches the model:** nothing. A session signal never prints and never
  writes a stop notice.
- **Opt-out:** the heartbeat's opt-outs turn it off too.

## The hook outcomes

While a task is claimed, `hook-outcome` (W3282, a port of stride W3280) posts
`after_doing` and `before_review` events to the same activity route, with the
same headers, hosts, token handling and 2-second limit: `step`, `state`,
`attempt`, `duration_ms`, `reason_code` `timed_out`, and `failed_command`.

- **The failing command is sent**, as written in `.stride.md`, cut to
  200 characters on a whole word. The server redacts it before storing it, but
  redaction cannot catch every secret: keep secrets out of `.stride.md`.
- **Never command output.** The call takes a section name, a state and a
  command number; it takes no free text and reads no stdin.
- **Opt-out:** the heartbeat's opt-outs turn it off too.

## The step events

While a task is claimed, the hooks post step events (W3331, a port of stride
W3273 and W3274): `claim` finished after a claim, `complete` started and the
skipped steps just before a completion, and `explorer`, `planner` or
`reviewer` started and finished around a subagent spawn.

- **Request:** `POST /api/tasks/<id>/activity` with the heartbeat's headers,
  hosts, token handling and 2-second limit, and the body
  `{"claim_id":<n>,"events":[…],"client":{"plugin":"stride-codex","version":"<v>"}}`.
  The body is written to a 0600 `.stride/.heartbeat-body.*` file and passed
  to curl as `--data-binary @file`, never in its argument list.
- **The prompt is never read.** The `agent-step` phases read only the agent
  type (`tool_input.agent_type`, else `tool_input.subagent_type`) and
  `tool_use_id`, inside `jq`, each checked against a fixed charset; the
  message, items, any prompt and the tool result never reach a shell variable,
  a file or a request. The completion's skipped steps are read from
  `workflow_steps` in `.stride/.outcomes-<stem>.json` (name, `dispatched`,
  `reason_code` and `reason`). A reason over 200 code points ends at its last
  whole word within them, and is left out when none fits, since half a secret
  would pass the server's redaction.
- **Never sent:** the prompt or message, `tool_use_id`, the command, the agent
  name, hook output, file contents or diffs, and never a hook step.
- **Local files:** `.stride/.step-sent.*` (empty markers),
  `.stride/.agent-step.*` (a start time in milliseconds) and
  `.stride/.heartbeat-body.*` (removed after each post). Log lines are tagged
  `step=<name>` and carry fixed fields only; never a body, a reason or the
  token.
- **What reaches the model:** nothing. The phases print nothing and always exit
  0.
- **Opt-out:** the heartbeat's opt-outs turn them off too.

## The waiting signal

While a task is claimed, the hooks tell the server when Codex asks the user
something and when the agent goes on (W3389, a port of stride W3378).

- **Request:** `POST /api/tasks/<id>/activity` with the heartbeat's headers,
  hosts, token handling and 2-second limit, and the body
  `{"claim_id":<n>,"events":[<event>],"client":{"plugin":"stride-codex","version":"<v>"}}`.
  `<event>` is one of three fixed texts:
  `{"step":"user_wait","state":"started","kind":"permission"}`, the same with
  `"kind":"question"`, and `{"step":"user_wait","state":"finished"}`.
- **What is read:** from the hook input, inside `jq`, the event's name,
  whether the tool is `request_user_input`, the kind of a model request, whether
  its thread is the session's own, and `agent_id`, checked against a fixed
  charset. Codex passes the whole input, which holds the command and the
  prompt; nothing else of it reaches a shell variable, a file or a request.
- **Never sent, logged or stored:** the prompt or question, the answer, the
  command, the tool's name and the session or thread id. `agent_id` is only part
  of a local file's name; it is never sent.
- **It gives no permission decision.** The `PermissionRequest` hook prints
  nothing and exits 0 whatever happens, so Codex shows its own prompt.
- **The end of a turn** (W3407) is one of those events: `Stop` can start a wait
  of the kind `question`. Codex passes the agent's last message in that input;
  the hook never takes it out, so the wait depends on the event alone.
- **Local files:** `.stride/.user-wait.<task>.<claim>.<main or sub-agent_id>`
  and `.stride/.user-wait-on.<task>.<claim>` (the word `permission` or
  `question`), `.stride/.user-wait.<task>.<claim>.turn` (the time of the `Stop`
  and the Stop gate's own counter line, a task's identifier and a number),
  `.stride/.turn-wait.<task>.<claim>.helper-<agent_id>`, `.cmd-<tool_use_id>`
  and `.model` (markers; the command itself is never stored)
  and `.free` (a time), `.stride/.user-wait-lock.*` (a process number) and
  `.stride/.user-wait-refused.*` (a marker). Log lines are tagged
  `step=user_wait` and carry the heartbeat's fixed fields only.
- **What reaches the model:** nothing beyond the heartbeat's stop message after
  a `409`.
- **Opt-out:** the heartbeat's opt-outs, such as `STRIDE_LIVE_REPORTING=0`,
  turn it off too.

## Other network calls

- **Attachment download** (on a successful claim): the files the claimed task
  lists, from the same API URL only, into `.stride/attachments/<IDENTIFIER>/`,
  never executed or unpacked. See README "The recorder".
- **The Stop gate** makes bounded `GET /api/tasks/next` and `GET
  /api/tasks/<id>` calls; the wait script polls `GET /api/tasks/next` or
  `GET /api/tasks/<id>` in continuous mode.

## Project folders made by someone else

The hooks run in every project you open, on every tool call, so the files in a
project folder are not trusted.

- **No write follows a link.** The hooks and scripts write their state files in
  `.stride/` to a temporary file and rename it into place, or create them only
  where nothing exists. A link in the place of one is replaced, or taken as an
  existing marker, and what it points at is left alone. The Stop gate allows the
  stop when its count is a link. `heartbeat.log` and the skip list are appended
  to only while they are regular files.
- **The agent's own commands** write a few files as the skills say, with a plain
  `>` or `tee`. Before every shell command the hook removes the links in
  `.stride/`, whatever their names, and those one folder down, and a link in the
  place of `.stride-changed-files.json` or its `.tmp`. This needs the
  `PreToolUse` registration on `Bash`, and `jq`. A download into `.stride/attachments/`
  through a link is refused instead.
- **A `.stride` that is a link is not used.** The hooks write, delete and send
  nothing on the strength of it, and a claim says so on standard error. The
  workflow stops at its first step and asks you to make it a real folder.
- **Your `.stride.md` is still yours to read first.** The agent runs its
  commands, so review it in a project you did not write.
