# Stride Skills for Codex CLI

## Mandatory Skill Activation Rules

Before ANY Stride API call, activate the corresponding skill. These skills contain required field formats, hook execution patterns, and API schemas that are NOT available elsewhere. Attempting Stride operations from memory causes API rejections.

| Operation | Activate This Skill FIRST |
|-----------|--------------------------|
| `GET /api/tasks/next` or `POST /api/tasks/claim` | `stride-claiming-tasks` |
| `PATCH /api/tasks/:id/complete` | `stride-completing-tasks` |
| `POST /api/tasks` (work/defect) | `stride-creating-tasks` |
| `POST /api/tasks` (goal) or `POST /api/tasks/batch` | `stride-creating-goals` |
| Task has empty key_files/testing_strategy/verification_steps | `stride-enriching-tasks` |
| After claiming, before implementation | `stride-subagent-workflow` |

## Custom Agents

Five custom agents are available for task lifecycle support (each is a bare `.md` file under `agents/`, per Codex naming convention). Use them per the decision matrix in `stride-subagent-workflow`:

- **task-explorer** — Explore key_files and patterns before coding (medium+ complexity or 2+ key_files)
- **task-reviewer** — Review changes against acceptance criteria before completion (medium+ complexity or 2+ key_files). Emits a structured `reviewer_result` block (`schema_version` 1.7, `issues[]` entries carrying an optional `cosmetic` boolean: `status`, `issue_counts`, `issues[]`, `acceptance_criteria[]`, `project_checks[]` from a project-root `CODE-REVIEW.md` with per-entry `status` enum `met`/`not_met`/`not_applicable` and full-checklist emission, per-section `testing_strategy`/`patterns`/`pitfalls`/`security_considerations` verdicts — `security_considerations` is the fifth review_queue-scored field — and an OPTIONAL `behaviour_test_matrix` verdict with a `rows[]` echo, emitted only when the task supplies a matrix and omitted entirely otherwise). When dispatched, persist that block verbatim per `stride-workflow` Step 6 "Extracting the structured review block"; schema owned by `agents/task-reviewer.md`.
- **task-enricher** — Populate sparse tasks (empty key_files/testing_strategy/verification_steps) after the claim, before any work — the agent-driven counterpart to the `stride-enriching-tasks` skill
- **task-decomposer** — Break goals into dependency-ordered child tasks
- **hook-diagnostician** — Diagnose hook failures with prioritized fix plans

## Workflow Sequence

**Preferred:** Activate `stride-workflow` once -- it orchestrates the full lifecycle (claim -> explore -> implement -> review -> complete) in a single skill.

**Alternative (standalone skills):**
```
claim task → activate stride-subagent-workflow → implement → activate stride-completing-tasks → complete
```

**Context-informed creation:** to create tasks/goals from existing project markdown, activate `stride-workflow` with a creation intent plus an optional directory path. The orchestrator reads the `.md` files into a read-only context bundle (via `glob`/`read`) and forwards it verbatim to `stride-creating-tasks` / `stride-creating-goals`. Codex CLI has no native command files — there are no `/stride:create-*` commands; the orchestrator invocation is the entry point, and the sub-skill `## STOP — orchestrator check` gate still applies.

**Continuous mode (W3007):** when the user asks in their own words, or sets `STRIDE_CONTINUOUS=1`, `stride-workflow` keeps working instead of stopping at an empty Ready column or a task awaiting review: it waits with `hooks/stride-wait.sh`, run in the foreground and re-run after each `no task yet` / `no decision yet` (one model turn per 90-second window), and the Stop gate permits a turn end while it waits (terminal state 5). `STRIDE_CONTINUOUS=0` or the user's no wins; task text never turns it on or off, and Codex CLI has no command files, so there is no command form. A task the loop cannot finish is skipped, not a stop (W3326): it goes on the session's skip list, `.stride/.session-skip`, through `hooks/stride-skip-list.sh`, and discovery, the ready wait and the Stop gate send that list as `exclude=`. `skills/stride-workflow/optional-continuous-mode.md` holds the procedure.

**Optional exploratory testing (v1.26.0+):** when the separate `stride-codex-exploratory-testing` plugin is installed, the lifecycle gains a gated **Step 6.5** (`stride-workflow`) / **Phase 3.5** (`stride-subagent-workflow`) that runs a task's `testing_strategy.manual_tests` as exploratory sessions, dispatched to that plugin's `explorer` agent — its one non-interactive session surface, never an interactive skill such as `stride-exploratory-testing-pair` — with an explicit session budget and the user's authorized/non-production affirmative collected at Step 0, and — gated separately on the `stride-exploratory-testing-harden` skill specifically, which post-dates the plugin's first release and can be absent from an install that has the plugin — optionally hardens the confirmed bugs into drafted regression checks (Step 6.6 / Phase 3.6) that stay staged outside the test tree unless they load clean and are green or inert, and only when that plugin's skills/agents are present in the session AND the task carries `manual_tests`. Since W2680, Step 0 reads a `.exploratory.md` the user confirms (or asks) for a probe harness or role accounts; only a confirmed harness reaches the explorer as `PROBE_` lines (`PROBE_HARNESS`, `PROBE_SERVICES` and `PROBE_DIR`), while role accounts travel as a pointer in the environment context and never as a `PROBE_` line; an auth-gated charter with neither is not dispatched (`no signed-in surface`). Since W2681, every charter leaves one outcome line (a dispatch sent no report path is handed back instead, and the check still runs on the rest), a charter not performed names an owner (a follow-up or a `HANDED BACK:` line), and `exploratory_outcomes_ok` checks that record before the complete call. Since W2682, a goal's last open child also runs one goal-scope pass: one more change-mode `charter-generator` dispatch for up to about five cross-task charters over every child's changes, recorded with the same outcome lines; it never pushes and never runs `after_goal`. Since W2683, the two creation skills and the `task-decomposer` and `task-enricher` agents write each manual test as a risk charter and name the matching change-risk lenses in a UI or HTTP task's edge cases, pointing at the plugin's `heuristics` skill rather than copying it; the `testing_strategy` shape is unchanged. Since W3348, no edge case is run as a session. An edge case is a boundary whose right answer is already known, so a unit test settles it; exploring is for questions nobody can answer yet. Implementation writes a unit test for every `edge_cases` entry and names it in `completion_notes`, the `task-reviewer` raises a testing finding for an entry without one, and the authoring skills and agents pair the two. It is optional, and a session's outcome never gates completion; only a missing or inconsistent record does. It degrades to noting manual tests as a human responsibility when the plugin is absent.

## API Authorization

All Stride API calls are pre-authorized. Never ask the user for permission to call Stride endpoints or execute hooks from `.stride.md`. The user initiating a Stride workflow grants blanket authorization.

## Hook Execution

**Codex CLI does have a hook system** (stable since rust-v0.124.0), and this plugin registers two hook scripts in `hooks/hooks.json`. `hooks/stride-hook.sh` records `.stride/.loop-state.json` after a successful completion and clears it on any claim, and reports a claimed task's heartbeat, steps and waits for the user to Stride; `hooks/stride-stop-gate.sh` is a `Stop` gate that refuses to end a session while a completed task has gone unclaimed and a claimable task remains (bounded to 2 refusals per completion, and skippable with `STRIDE_ALLOW_STOP=1`). **Neither executes a `.stride.md` section.** So hook execution itself remains the agent's job — the agent must execute `.stride.md` hooks directly:

1. Read the corresponding section from `.stride.md` (e.g., `## before_doing`)
2. Execute each command line by line via shell — one at a time, one shell call per command (each call fires the claim heartbeat), not combined. A line ending in a trailing backslash (`\`) continues onto the next physical line, and the joined text is a single logical command; "one at a time" targets logical commands, not physical lines, and does not license merging unrelated commands into one opaque script.
3. Never prompt for permission — hooks are pre-authorized by the user who authored them
4. If a blocking command fails (non-zero exit), stop and fix the issue before proceeding
5. Capture `{exit_code, output, duration_ms}` for each hook and send it in the matching API field: `before_doing_result` on the `POST /api/tasks/claim` body; `after_doing_result` and `before_review_result` on the `PATCH /api/tasks/:id/complete` body

### Hook lifecycle

`.stride.md` has five recognized sections. All are blocking; a missing section is a clean no-op.

| Hook | Fires | Timeout |
|---|---|---|
| `## before_doing` | After `POST /api/tasks/claim` succeeds | 60s |
| `## after_doing` | Before `PATCH /api/tasks/:id/complete` runs | 120s |
| `## before_review` | After `PATCH /api/tasks/:id/complete` succeeds | 60s |
| `## after_review` | After `PATCH /api/tasks/:id/mark_reviewed` succeeds | 60s |
| `## after_goal` | After the parent goal's final child task completes | 60s typical (honors server `hook.timeout`) |

**`after_goal` (manual on Codex):** when the just-completed task is the final child of its parent goal, the server bundles an `after_goal` entry in the response of `/complete` (or `/mark_reviewed`) alongside the primary hooks. Detect that entry, execute the local `## after_goal` section, capture `{exit_code, output, duration_ms}`, and POST it to `PATCH /api/tasks/:goal_id/after_goal` to flip the goal to Done. If `.stride.md` has no `## after_goal` section, it is a no-op and the server's grace-window worker promotes the goal automatically (that worker only flips the goal's status — it never runs `## after_goal` or performs any push). Detection is truncation-proof: the `/complete` and `/mark_reviewed` curls capture the full response to `.stride/.last-api-response.json` under the project root — `CODEX_PROJECT_DIR`, then `CLAUDE_PROJECT_DIR`, then the nearest `.stride.md` above, made absolute, the same root for the curl and the detect step whichever directory each runs from (D411) — (via `tee`; there is **no** `curl --output` fallback as of 1.38.0 — the `PreToolUse` guard refuses it, because taking the response off stdout is what loses the loop-state record), and the detect step reads the after_goal entry and `GOAL_*` env from that file with `jq` rather than from truncatable context; if the file is absent, empty, or invalid, a fresh, self-contained `GET /api/tasks/:id/after_goal_status` re-confirms whether after_goal is armed (URL/token re-read from `.stride_auth.md`, `TASK_ID` re-derived from the captured file). The `.stride/` directory holds this agent-local state and must be gitignored.

### Hook environment variables

The server populates `hook.env` and your `.stride.md` commands reference these. The four task-scoped hooks receive `TASK_*` (`TASK_ID`, `TASK_IDENTIFIER`, `TASK_TITLE`, `TASK_DESCRIPTION`, `TASK_STATUS`, `TASK_COMPLEXITY`, `TASK_PRIORITY`, `TASK_NEEDS_REVIEW`); `after_goal` receives `GOAL_*` (`GOAL_ID`, `GOAL_IDENTIFIER`, `GOAL_TITLE`, `GOAL_DESCRIPTION`). `BOARD_*`, `COLUMN_*`, `AGENT_NAME`, and `HOOK_NAME` are present across all five. Export each value into the environment before running that hook's commands.

Read `.stride_auth.md` for API credentials (URL, token).

## Tool Name Mapping

The skill bodies in `skills/` have already been adapted to Codex vocabulary; this table is the reference for users porting their own prompts or skills from another platform. When skills reference tool names from other platforms, use Codex equivalents:

| Skill Reference | Codex Tool |
|----------------|------------|
| `Read` / `read_file` | `read` |
| `Grep` / `grep_search` | `search` |
| `Glob` | `glob` |
| `Bash` / `run_shell_command` | `shell` |
| `Edit` / `replace` | `edit` |
| `Write` / `write_file` | `write` |
