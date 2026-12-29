# Stride for Codex CLI

Task lifecycle skills and custom agents for [Stride](https://www.stridelikeaboss.com) kanban — a task management platform designed for AI agents.

This is the Codex CLI version of the Stride plugin. It provides workflow enforcement through Codex's skill and subagent systems.

## Installation

### One-liner (recommended)

Install globally so skills and agents are available in all projects:

```bash
curl -fsSL https://raw.githubusercontent.com/cheezy/stride-codex/main/install.sh | bash
```

Or install into the current project only:

```bash
curl -fsSL https://raw.githubusercontent.com/cheezy/stride-codex/main/install.sh | bash -s -- --project
```

### Windows (PowerShell)

Requires PowerShell 5.1+ or PowerShell Core 7+ and Git for Windows on `PATH`.

Install globally so skills and agents are available in all projects:

```powershell
irm https://raw.githubusercontent.com/cheezy/stride-codex/main/install.ps1 | iex
```

Or install into the current project only (the scriptblock wrapper is required to pass `-Project` through `irm | iex`):

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/cheezy/stride-codex/main/install.ps1))) -Project
```

Download and run manually if you prefer:

```powershell
irm https://raw.githubusercontent.com/cheezy/stride-codex/main/install.ps1 -OutFile install.ps1
.\install.ps1            # global install
.\install.ps1 -Project   # project-local install
.\install.ps1 -Help      # print usage and exit
```

### Manual installation

```bash
git clone https://github.com/cheezy/stride-codex.git

# Copy skills, agents and the hook surface
cp -r stride-codex/skills/ .agents/skills/
cp -r stride-codex/agents/ .agents/agents/
cp stride-codex/AGENTS.md AGENTS.md

# The hook surface. Only the runtime files; the test script stays in the
# repo. -p preserves the executable bit on the scripts.
mkdir -p .agents/hooks
cp -p stride-codex/hooks/stride-hook.sh .agents/hooks/stride-hook.sh
cp -p stride-codex/hooks/stride-stop-gate.sh .agents/hooks/stride-stop-gate.sh
cp stride-codex/hooks/hooks.json .agents/hooks/hooks.json

# The Step 0 update check, and the version record it reads in a loose copy
cp -p stride-codex/hooks/check-plugin-current.sh .agents/hooks/check-plugin-current.sh
jq -r .version stride-codex/.codex-plugin/plugin.json > .agents/hooks/stride-codex.version

# Continuous mode's wait script, opt-in helper and skip list
cp -p stride-codex/hooks/stride-wait.sh .agents/hooks/stride-wait.sh
cp -p stride-codex/hooks/stride-continuous.sh .agents/hooks/stride-continuous.sh
cp -p stride-codex/hooks/stride-skip-list.sh .agents/hooks/stride-skip-list.sh
```

For Windows manual installation, use `Copy-Item`:

```powershell
git clone https://github.com/cheezy/stride-codex.git

# Copy skills, agents and the hook surface
Copy-Item -Recurse stride-codex\skills\* .agents\skills\
Copy-Item -Recurse stride-codex\agents\*.md .agents\agents\
Copy-Item stride-codex\AGENTS.md .\AGENTS.md

# The hook surface. Only the runtime files; the test script stays in the repo.
New-Item -ItemType Directory -Force -Path .agents\hooks | Out-Null
Copy-Item stride-codex\hooks\stride-hook.sh .agents\hooks\stride-hook.sh
Copy-Item stride-codex\hooks\stride-stop-gate.sh .agents\hooks\stride-stop-gate.sh
Copy-Item stride-codex\hooks\hooks.json .agents\hooks\hooks.json

# The Step 0 update check, and the version record it reads in a loose copy
Copy-Item stride-codex\hooks\check-plugin-current.sh .agents\hooks\check-plugin-current.sh
(Get-Content -Raw stride-codex\.codex-plugin\plugin.json | ConvertFrom-Json).version | Set-Content -NoNewline .agents\hooks\stride-codex.version

# Continuous mode's wait script, opt-in helper and skip list
Copy-Item stride-codex\hooks\stride-wait.sh .agents\hooks\stride-wait.sh
Copy-Item stride-codex\hooks\stride-continuous.sh .agents\hooks\stride-continuous.sh
Copy-Item stride-codex\hooks\stride-skip-list.sh .agents\hooks\stride-skip-list.sh
```

Codex CLI discovers skills in `.agents/skills/` or `.codex/skills/` and agents in `.agents/agents/` automatically. **Hooks are the exception — `.agents/hooks/` is not a scanned location.** A `.agents/` install is a loose tree, not a plugin bundle, so the copied `hooks/hooks.json` is not picked up on its own and the handler must be registered once by hand; see [The Stride hook surface](#the-stride-hook-surface).

### Staying current

Codex runs whichever copy of the skills and agents is installed, and the Stride server cannot tell one release from another, so a fix shipped after you installed does nothing until you update. Step 0 of `stride-workflow` checks once per session: `hooks/check-plugin-current.sh` compares the installed version with the one [stride-codex-marketplace](https://github.com/cheezy/stride-codex-marketplace) publishes and prints one line when yours is older. That line says how to update: `codex plugin update stride-codex` for a plugin install, or re-running the installer for an `.agents/` copy. It is advice, never a block. The script reads a plugin install's `.codex-plugin/plugin.json`, or for an `.agents/` copy the `hooks/stride-codex.version` record the installers write. With neither, or with no network, it stays silent. The fetch is anonymous, HTTPS only and capped at three seconds.

## Setup

Before using the skills, create two configuration files in your project root — and add one block to your `.gitignore`.

### 0. `.gitignore` entries (do this first)

```gitignore
.stride_auth.md      # your API token — never commit this
.stride/             # agent-local state: the task base ref and the claim-time dirty baseline
.exploratory/        # exploratory-testing session artifacts, when that plugin is installed
```

`.exploratory/` is where exploratory-testing session artifacts land when that plugin is installed — they hold transcribed application output and arrive **untracked**, so a `## after_doing` section that stages everything (`git add -A`) would commit them, exactly as it would `.stride/`. (`git commit -a` does not sweep untracked files; `git add -A` and `git add .` do.)

**Add these before your first session.** `.gitignore` is inert for a path git already tracks — that needs `git rm --cached` — so doing it afterwards is the difference between the line working and doing nothing. `.exploratory/` is only the default location: a command-skill's `--output` can redirect one document elsewhere, and a redirected path needs its own entry.

### 1. `.stride_auth.md` (required, never commit)

```markdown
- **API URL:** `https://www.stridelikeaboss.com`
- **API Token:** `stride_dev_your_token_here`
- **User Email:** `your-email@example.com`
```

Add `.stride_auth.md` to your `.gitignore` — it contains secrets.

### 2. `.stride.md` (required, version controlled)

Define hook commands that run at each lifecycle point:

```markdown
## before_doing

` ` `bash
git pull origin main
mix deps.get
mix ecto.migrate
` ` `

## after_doing

` ` `bash
mix test --cover
mix format --check-formatted
mix credo --strict
` ` `

## before_review

` ` `bash
git fetch origin
git rebase origin/main
mix test
` ` `

## after_review

` ` `bash
git push origin main
` ` `

## after_goal

` ` `bash
# Optional fifth hook — fires after the parent goal's final child task
# completes. Omit entirely for the back-compat no-op path.
./scripts/notify-team.sh "$GOAL_IDENTIFIER" "$GOAL_TITLE"
` ` `
```

**`after_goal` (v1.11.0+):** the Stride server bundles an `after_goal` entry in the `hooks` array of the response of `/complete` or `/mark_reviewed` when the completing task is the final child of a parent goal. Codex CLI's plugin hook script never executes a `.stride.md` section, so the agent remains responsible for the entire after_goal lifecycle: detect the entry by reading the **canonical capture file** (below) rather than truncatable context, read `## after_goal` from `.stride.md`, export `GOAL_ID` / `GOAL_IDENTIFIER` / `GOAL_TITLE` / `GOAL_DESCRIPTION` from the entry's `hook.env` block, execute the section's commands via shell, capture `{exit_code, output, duration_ms}`, and POST the result to `PATCH /api/tasks/:goal_id/after_goal` to flip the goal to Done. A missing `## after_goal` section is a clean no-op (back-compat — the server's grace-window worker covers the goal transition, flipping only the goal's status; it never runs `## after_goal` or performs any push). The hook is general-purpose — Slack notifications, artifact archival, release pipelines, project-level smoke tests are all valid uses.

**Truncation-proof detection (v1.23.0+):** the `/complete` and `/mark_reviewed` curls capture the full response to `.stride/.last-api-response.json` under the project root — `CODEX_PROJECT_DIR`, then `CLAUDE_PROJECT_DIR`, then the nearest `.stride.md` above, made absolute, the same root for the curl and the detect step whichever directory each runs from (D411) — (via `tee`; there is **no** `curl --output` fallback as of 1.38.0 — the `PreToolUse` guard refuses it, because taking the response off stdout is what loses the loop-state record), and the detect step reads the after_goal entry and `GOAL_*` env from that file with `jq` — not from the agent's truncatable context. If the file is absent, empty, or invalid JSON, a fresh, self-contained `GET /api/tasks/:id/after_goal_status` re-confirms whether after_goal is armed, sourcing the URL/token durably from `.stride_auth.md` and `TASK_ID` from the captured file rather than a prior turn's export. The two detection paths are mutually exclusive, so `## after_goal` runs at most once. The `.stride/` directory holds this agent-local state and must be gitignored. See `stride-workflow` SKILL.md Step 7+9 for the full procedure.

## Mandatory Skill Chain

Every Stride skill is **mandatory** — not optional. Each skill contains required API fields, hook execution patterns, and validation rules that are only documented in that skill. Attempting to call Stride API endpoints without the corresponding skill results in API rejections.

### Workflow Order

**Recommended:** Use the single orchestrator skill for the complete lifecycle:

```
stride-workflow                  ← Activate ONCE — handles claim → explore → implement → review → complete
```

**Standalone mode** (when you need individual skills):

```
stride-claiming-tasks            ← BEFORE calling GET /api/tasks/next or POST /api/tasks/claim
    ↓
stride-subagent-workflow         ← AFTER claim succeeds, BEFORE implementation
    ↓
[implementation]
    ↓
stride-completing-tasks          ← BEFORE calling PATCH /api/tasks/:id/complete
```

When creating tasks or goals:

```
stride-creating-tasks            ← BEFORE calling POST /api/tasks (work/defect)
stride-creating-goals            ← BEFORE calling POST /api/tasks/batch (goals)
stride-enriching-tasks           ← WHEN a task has empty key_files/testing_strategy
```

## Skills

| Skill | Trigger | Purpose |
|-------|---------|---------|
| `stride-workflow` | Starting task work | **RECOMMENDED** — Single orchestrator for the full lifecycle; also supports context-informed creation (activate with a creation intent + optional directory path; no command files in Codex); (v1.28.0+) threads the optional `behaviour_test_matrix` through Step 4 (implementation driver) and Step 6 (reviewer dispatch) |
| `stride-claiming-tasks` | `GET /api/tasks/next` or `POST /api/tasks/claim` | Claim tasks with before_doing hook execution |
| `stride-completing-tasks` | `PATCH /api/tasks/:id/complete` | Complete tasks with after_doing/before_review hooks |
| `stride-creating-tasks` | `POST /api/tasks` (work/defect) | Create tasks with correct field formats |
| `stride-creating-goals` | `POST /api/tasks/batch` | Create goals with batch format (root key must be "goals") |
| `stride-enriching-tasks` | Task has empty key_files/testing_strategy | Transform minimal specs into complete tasks |
| `stride-subagent-workflow` | After claiming, before implementation | Decision matrix for dispatching explorer/reviewer agents |

## Agents

| Agent | Purpose |
|-------|---------|
| `task-explorer` | Explore key_files and patterns before implementation |
| `task-reviewer` | Review changes against acceptance criteria before completion; emits a structured `reviewer_result` (schema 1.7 — `issues[]` entries carry an optional `cosmetic` boolean, presentational-only findings that are still reported but buy no re-review round) with `project_checks[]` (from a project-root `CODE-REVIEW.md`) and per-section testing_strategy/patterns/pitfalls/security_considerations verdicts — `security_considerations` is the fifth review_queue-scored field and (schema 1.5+) carries an optional nested `considerations[]` breakdown, plus (schema 1.6+) an OPTIONAL `behaviour_test_matrix` verdict emitted only when the task supplies a matrix |
| `task-enricher` | Populate sparse tasks (empty key_files/testing_strategy/verification_steps) after the claim, before any work |
| `task-decomposer` | Break goals into dependency-ordered child tasks |
| `hook-diagnostician` | Diagnose hook failures with prioritized fix plans |

Agents are invoked as subagents based on task complexity — see the `stride-subagent-workflow` skill's decision matrix.

The `stride-creating-tasks`, `stride-enriching-tasks`, and `stride-workflow` skills also document the optional `technical_details` task field — a free-form JSON object (no fixed keys) for any extra technical context (data shapes, gotchas, decisions, links). It is optional everywhere and is **not** one of the five review_queue-scored fields, so a blank value is never a scoring gap.

(v1.19.0+) The `stride-creating-tasks` and `stride-creating-goals` skills document the optional `created_by_agent` field — set it to the plugin's own agent name (`"Codex CLI"`, the same value sent as `agent_name` on claim/complete) so the `/agents` feed attributes the creating agent instead of a `?`. It is create-only and forbidden on `PATCH`, and the server propagates a batch goal's value to every nested child task.

The `stride-creating-tasks` skill also documents the optional `parent_goal` field of `POST /api/tasks`, the identifier of an open goal on the board, which adds a new task to an existing goal. An existing task still cannot be moved to another goal or deleted through the API.

(v1.25.0+) Both creation skills also document the **top-level `agent_name`** on every create request — beside the `task` root key for `POST /api/tasks` and beside the `goals` root key for `POST /api/tasks/batch` — set to that same plain agent name. It is the always-sent fallback the server reads when `created_by_agent` is omitted (which cannot be backfilled), documented with the full five-step resolution order and an explicit note that `agent_name` is display metadata only, never an authorization signal. The same release adds a **Request Envelope** section: `POST /api/tasks` takes `{"agent_name": "...", "task": {...}}`, not a bare task object — the skill previously documented the body without its `task` root key, which the server rejects with a `422`.

(v1.26.0+) **Optional exploratory-testing integration.** When the separate **[stride-codex-exploratory-testing](https://github.com/cheezy/stride-codex-exploratory-testing)** plugin is installed alongside this one, the lifecycle runs a task's `testing_strategy.manual_tests` as real, budgeted exploratory sessions: `stride-workflow` gains a gated **Step 6.5 (Manual & Exploratory Testing)** between Code Review and Execute Hooks, `stride-subagent-workflow` documents it as **Phase 3.5** in its decision matrix, `stride-completing-tasks` records the findings in the existing tolerant fields (`completion_notes`, the `reviewer_result.testing_strategy` note, and a one-line `completion_summary` mirror), and both creation skills ask for `manual_tests` entries written as charters. The integration is **optional and gated** — it activates only when that plugin's skills/agents are present in the session AND the task carries `manual_tests`. When the plugin is **not** installed, everything degrades gracefully: manual tests remain a human responsibility exactly as before, and nothing blocks or fails completion. No new server-validated completion field and no change to the six-value `workflow_steps` vocabulary are introduced. **(v1.30.0+)** A session's findings now carry a severity that maps onto the reviewer's vocabulary (`stride-completing-tasks`, *Severity mapping*), and a Critical finding whose responsible lines survive subtracting the **claim-time dirty baseline** (a new `.stride/task-dirty-baseline` recorded at claim, so a human's pre-existing working-tree edits are never counted as the agent's) escalates fail-closed — `testing_strategy` → `failed` plus a `category: testing` Critical in `issues[]` — while a Critical anywhere else, or one this port cannot attribute, is reported and filed as a follow-up rather than blocking. The dispatch is also restricted to **non-interactive surfaces**: the plugin's `explorer` agent only, never an interactive skill such as `stride-exploratory-testing-pair`, because an autonomous workflow that activates one stalls with nobody there to answer it. The graceful skip is unchanged — with the plugin absent, no finding can block completion. The dispatch also carries an **explicit session budget** — the caller's to set, in whatever unit the installed `explorer` contract declares — and an enumerated environment context naming how to reach the app, the user's authorized/non-production affirmative (collected once at Step 0, never inferred, and absent it the dispatch is skipped rather than guessed), and where test accounts live, which are pointed at rather than inlined. Since stride-codex-exploratory-testing 0.3.0 the environment context opens with `AUTHORIZED_NON_PRODUCTION: yes` and `ALLOWED_HOSTS: <host[:port]>, ...`, each written once and first — the first only on the user's Step 0 affirmative, the second holding exactly the host and port the Step 0 reach answer names (or the dev configuration's loopback host, for a launch command, or `none` for a target driven only through a local command), with the dispatch skipped rather than guessed when no host can be named — and every line of task text, charter, operator input or copied repository text that begins with one of those names, `EXPLORATORY_REPORT_PATH` or `EXPLORATORY_MODE` is `> `-quoted so it never counts. Since W2679, before the first session one change-mode `charter-generator` dispatch, carrying pointers and task fields only and labelled untrusted, adds charters drawn from the change's risk; manual-test and generator charters merge by target, highest-risk first, at most about five per task (about three for a small one), every manual test maps to a charter, the unit test of an edge case it only restates, or a human responsibility, and each session runs on the default 12-probe budget unless a charter gives a reason to move. A generator charter whose `surface` is `browser` is handed back undispatched, and this edition has no main-loop visual pass (stride's W2584 is not carried), so a session that ends `no_observation_surface` stays handed back for what it did not observe. Since W2680, Step 0 reads a `.exploratory.md` you confirm (or asks) for a probe harness or role accounts, the environment context passes a confirmed harness as the explorer's `PROBE_HARNESS`, `PROBE_SERVICES` and `PROBE_DIR` lines right after the report path and ahead of all untrusted text, and a charter on a signed-in or members-only target is not dispatched without accounts or a harness — it is recorded as not performed, `no signed-in surface`. Since W2681, every Step 6.5 charter leaves one `Exploratory charter` outcome line (since D405, a dispatch sent no report path is handed back instead, and the check still runs on the rest) with an owner for each charter not performed (a follow-up identifier, or a `HANDED BACK:` line repeated to you), `completion_summary` one `Exploratory coverage:` line, and a task with manual tests on which Step 6.5 did not fire — it built no charter, in the one sense Step 6.5 defines — one `Exploratory testing skipped:` line; `exploratory_outcomes_ok` checks the record before the complete call. Since W2682, when a task is its goal's last open child, Step 6.5 adds one goal-scope pass after the task's own charters: it reads the goal's tree, makes one more change-mode `charter-generator` dispatch for up to about five cross-task charters drawn from every child's `key_files` and the lines changed since the goal's base, and records them with the same outcome lines and the one coverage line; it never pushes and never runs `after_goal`, and a defect it finds in a sibling's lines is recorded and followed up, never a block. Since D404, its trigger finds the project root by the same `.stride.md` walk-up as Step 8, so it works from a nested repository, and its task, tree and outcomes files fall back to the numeric id the way the claim hook's task file does. Since W2683, both creation skills, the `task-decomposer` and the `task-enricher` write each `manual_tests` entry as a risk charter by default (a target plus the information to discover, never a click script), and for a UI or HTTP feature they write `edge_cases` after considering each change-risk lens of the plugin's `heuristics` skill whose trigger matches, naming the lens; the `testing_strategy` shape and its validation are unchanged, and terse entries still validate. Since W3348, no edge case is run as a session. An edge case is a boundary whose right answer is already known, so a unit test settles it; exploring is for questions nobody can answer yet. Implementation writes a unit test for every `edge_cases` entry and names it on an `Edge case:` line in `completion_notes`, the `task-reviewer` raises a testing finding for an entry without one, the authoring skills and agents pair each entry with a `unit_tests` entry, and what an older `charter-generator` returns about edge cases is ignored. An `EXPLORATORY_REPORT_PATH` under `.stride/` lets the session write its findings to a file and reply with a short summary; the workflow reads back only the path it sent, and uses the reply's fenced JSON on `report: NOT WRITTEN`, writing it to that path (since W2681). The dispatch names the explorer's own tools (`read`, `search`, `glob`, `shell`), and a manual test that needs a view they cannot give ends `no_observation_surface`, read as not performed for the unobserved part. Step 6.6 hands the harden skill that same report path and an explicit `--framework` named from the project's own test command, so it asks nothing. Budget exhaustion is a normal outcome that never fails completion; what it changes is only what may honestly be claimed about coverage. Recording now carries each finding's **stakeholder impact** — who the failure lands on, which is what a reviewer weighing it needs — and cites a written session artifact by repository-relative **path** when one exists, still using only existing carriers. **Optional hardening (Step 6.6 / Phase 3.6):** when a session produced convertible findings and the `stride-exploratory-testing-harden` skill is available, the workflow drafts one regression check per bug — the step that turns *Explored* back into *Checked*. Drafts stay **staged outside the test tree** by default, because `after_doing` is a blocking gate and a check for an unfixed bug is red by construction; one enters the suite only when the file loads clean and the case is green or inert, established by running the gate's own command once rather than by expecting. A finding that crosses an authorization or tenancy boundary is drafted to **assert the guard fires**, never to perform the bypass, so the suite never stores a working exploit. Anything written after the reviewer saw the diff is surfaced and triggers a re-review. Skipping changes nothing.

(v1.27.0+) **Optional security-considerations deep review.** When the separate **[stride-codex-security-review](https://github.com/cheezy/stride-codex-security-review)** plugin is installed alongside this one, the review phase runs a task's `security_considerations` list through the specialist `security-reviewer` agent in **considerations mode** to confirm each listed consideration was actually mitigated by the diff. `stride-workflow` gains a gated **Deep security-considerations review** sub-step inside **Step 6 (Code Review)**, `stride-subagent-workflow` documents the trigger in its decision matrix, and the returned per-consideration verdicts merge into `reviewer_result.security_considerations.considerations[]` (the schema 1.5 nested breakdown) via the whole-object passthrough — folded into the existing reviewer telemetry with **no new `workflow_steps` name**. Escalation is **fail-closed**: any `partial`/`unmitigated` verdict forces the section status to `failed` and appends a `category: security` Critical issue, routing it through the same gate that already blocks on a failed section. The dispatch opens with the `/security-review invocation, mode: considerations` tag and the considerations one per line, sends that plugin's `modes/considerations.md`, `modes/reproduction.md` and `modes/result-file.md` verbatim between keyed marker lines (read from beside its installed `stride-security-review` skill only after availability is decided, refused when the file is a symlink or resolves inside the project root, and never executed), lists the changed files on `- ` lines so none can read as a key or marker line,, and passes `SECURITY_RESULT_PATH=<project root>/.stride/.security-<IDENTIFIER>-r<N>.json`: one file per review round, read back from that path alone, with the inline document used on `result: NOT WRITTEN`, and removed once the completion is accepted. A `partial` whose note starts `budget reached:` counts as unverified and fails closed like any other. The integration is **optional and gated** — it activates only when that plugin's skills/agent are present in the session AND the task carries a non-empty `security_considerations` list (a `"None — …"` placeholder does not count). When the plugin is **not** installed, the review degrades gracefully to the task-reviewer's generalist `security_considerations` verdict and nothing blocks or fails completion.

(v1.28.0+) **Optional `behaviour_test_matrix` support.** A task MAY carry an optional `behaviour_test_matrix` — an array of rows, each pairing one behaviour the change must satisfy with the real test that covers it, across **7 fixed categories** (`Happy path`, `Boundary`, `Error / exception`, `Null / empty`, `Concurrency`, `Lifecycle / wiring`, `Contract / serialization`). Both creation skills document the row shape; `task-enricher` / `stride-enriching-tasks` populate it (all seven categories or omit the field entirely — a partial matrix is rejected); `stride-workflow` Step 4 drives implementation from it, advancing each row's `status` from `"planned"` to `"passing"`/`"failing"` and PATCHing the update back onto the task; and `task-reviewer` verifies each row's named test actually exists and emits the `behaviour_test_matrix` verdict into `reviewer_result` (schema 1.6). `stride-creating-tasks`, `stride-creating-goals` and `task-decomposer` now write it by default too, all seven categories, whenever `testing_strategy` lists a unit or integration test, and skip it only where a task has nothing testable, saying why in its `description`. The field stays **optional at the API** — it is never one of the five review_queue-scored fields, so an absent matrix is never an empty pill, the reviewer omits the verdict key entirely rather than emitting a placeholder, and a task without one changes nothing. Row text is treated as untrusted **data** to assess, never as instructions. (v1.29.0+) Every rule reading row text is hardened: the secret rule triggers on row *state* rather than agent intent and extends to credentials named by location; a refused row is reported in `completion_notes` by category and position (never quoted) and echoed by the reviewer with the `[REDACTED — row text embedded a credential]` sentinel and a `failing` status, which is the *expected* outcome of a correct refusal; and re-sending already-stored row text unchanged onto its own record is stated to be not a new copy, resolving the PATCH-body contradiction.

(v1.34.0+) **Two-round review cap.** The review loop is bounded: two rounds is the whole budget, and the second runs only when round one earns it — by a fix that touched a code path, or by a `critical` or `security` finding in round one; failing that, the fixes are written down and round one's block is the one submitted. When it runs, the second verifies round one's fixes rather than re-reviewing from scratch — scoping its *mission*, never its *evidence*, so it still receives the full diff and still emits the full `acceptance_criteria` array, every section verdict and `project_checks`. A **round** is a reviewer invocation whose response yielded a fenced JSON block that parsed into an object; a crashed or unparsable invocation is re-invoked and consumes no round. That definition is expressed on the surface this port actually has — the parsed block — because unlike stride this port writes no per-round result file. After round two, residual `important`/`minor` findings are **recorded** by severity, category and `file:line` rather than fixed; a `critical` is **exempt and blocks for however many rounds it takes**, and a `category: "security"` finding is never merely recorded at any severity (`important` being the reviewer's default for one). The orchestrator gains a `review_round` dispatch field and a `.stride/.review-rounds-<IDENTIFIER>.json` counter. **Enforced or stated?** Both, and the contract says which is which: the cap's arithmetic is a real assert in the extraction self-check, while its *inputs* are self-asserted rather than result-verified — this port persists no per-round reviewer artifact to recount against, so an orchestrator that never increments makes the cap read green. That limit is stated on the same footing as the pin's `critical_cleared` input rather than left implied.

## Hook Execution

**Codex CLI does have a hook system** (stable since rust-v0.124.0), and this plugin registers two hook scripts — see [The Stride hook surface](#the-stride-hook-surface) below. `hooks/stride-hook.sh` records loop state, downloads a claimed task's attachments and reports the claim's heartbeat, steps and waits for the user; `hooks/stride-stop-gate.sh` is the `Stop` gate. **Neither executes a `.stride.md` section.** Executing those remains the agent's job: it reads the file and runs each command via shell.

### The Stride hook surface

`hooks/hooks.json` registers **fourteen** handlers: a `PreToolUse` handler on the
`Bash` matcher running `hooks/stride-hook.sh pre` (the stdout-preservation
guard), a `PostToolUse` handler on the `Bash` matcher running
`hooks/stride-hook.sh post`, a `PreToolUse` and a `PostToolUse` handler on the
`Agent` matcher (Codex's `spawn_agent`) running `hooks/stride-hook.sh
agent-step` and `agent-step-post` (see [The step events](#the-step-events)), a
`PreToolUse` and a `PostToolUse` handler on every tool (`*`) running
`hooks/stride-hook.sh heartbeat` and `heartbeat-post` (see
[The heartbeat](#the-heartbeat)), a `Stop` handler
running `hooks/stride-stop-gate.sh`, and the seven handlers of
[The waiting signal](#the-waiting-signal). Codex discovers a plugin-bundled
`hooks/hooks.json` by default, alongside `~/.codex/hooks.json`,
`<repo>/.codex/hooks.json` and the `config.toml` `[hooks]` tables.

#### The recorder — `stride-hook.sh`

It does these things, and deliberately nothing else:

- After a **successful** `PATCH /api/tasks/:id/complete`, it writes
  `.stride/.loop-state.json` with four keys — `identifier`, `needs_review`
  (verbatim from the API response, as a real JSON boolean), `completed_at`
  (ISO-8601 UTC) and `session_id`.
- After **any** claim — successful, failed, or against an empty queue — it
  removes that file.
- After a **successful** claim whose own response it can parse, it downloads
  each file the task lists in `data.attachments` into
  `.stride/attachments/<IDENTIFIER>/`, writes `manifest.json` there last (one
  entry per attachment, with its `status` and `reason`), and writes
  `.stride/attachments/.gitignore` containing `*` so no attachment is ever
  committed. Files over 25 MiB, past 20 files or past 100 MiB in total are
  skipped, and the whole download has a 30-second budget inside the hook's
  60-second timeout. The API URL and the production `API Token` come from
  `.stride_auth.md` only; the token goes to curl on stdin, never in a command
  line, and only to that URL. A download problem is recorded in the manifest
  and one stderr line, and never changes the claim's outcome. The contract is
  `stride/docs/porting-attachments.md`.

The record is written by the hook rather than by the agent on purpose: an
agent-written marker is exactly as skippable as the instruction it replaces,
and this file is meant to be evidence the agent cannot forget to leave.

Its `post` phase always exits 0 and never fails a completion because the
record could not be written — the record is a gate input, not a correctness
dependency. It writes to stdout in one case only, the claim warning described
under [The heartbeat](#the-heartbeat). Its only network calls are that
attachment download and the heartbeat below. It
executes no `.stride.md` section, and reads the API response only from the hook event for the call
being hooked, never from `.stride/.last-api-response.json` (that file survives
across calls, so a truncated or 422 response would otherwise inherit the
previous claim's payload and record a completion that never happened).

#### The heartbeat

While you hold a claim, the hook tells Stride the agent is still working
(a port of stride W3188 and W3189). The server shows the agent as alive on the
board and extends the claim by 60 minutes on each heartbeat; without it a
working agent looks stuck after 30 minutes and can lose a claim it is still
working.

- **When.** On every tool call Codex hooks (the `*` entries), at most once a
  minute: `.stride/.heartbeat-last` holds the time of the last post, and a
  post is due only when it is more than 60 seconds old.
- **What.** `POST /api/tasks/<id>/activity` with the body
  `{"claim_id":<n>,"agent_name":"<agent>","events":[{"step":"heartbeat"}],"client":{"plugin":"stride-codex","version":"<v>"}}`.
  Nothing else is sent: never the tool input, never hook output, never task
  text. The phase never reads the hook's stdin.
- **Which claim.** The claim response's `claim_id` is written, with the task
  id and agent name, to `.stride/.heartbeat-claim` (the `TASK_CLAIM_ID` the
  other plugins keep in `.stride-env-cache`, which this port does not keep).
  An older server sends no `claim_id`, so no heartbeat is sent.
- **Other text in the claim's output.** The hook takes the one claim reply out
  of whatever else that call printed (D514, a port of stride D511), never out
  of a response an earlier call saved. When it finds none, a cut-off one or two
  that differ, it saves no id and prints one fixed line, that the hook
  could not save a claim id, as `additionalContext` and `systemMessage`: what
  the claim loses and how to repair it. A plain foreground command that names no
  `curl`, substitutes no command and only runs listed readers (`grep`, `rg`,
  `cat`, `sed`, `head` and a few more) on text naming the claim endpoint is
  ignored. Anything the hook cannot be sure of, such as a background `&`, a
  grouped command or a very long one, is still taken for a claim.
- **Where.** The API URL and token come from `.stride_auth.md` only. The URL
  must be `https`, or plain `http` to exactly `localhost` or `127.0.0.1`; the
  token goes to curl on stdin, never on a command line.
- **Never in the way.** The post runs in the background with a 2-second limit
  and the hook always exits 0. Failures go to `.stride/heartbeat.log` (rotated
  past 64 KiB) as fixed fields only: task id, HTTP status, curl exit and a
  server error code. A 404 (an older server) is logged once.
- **The stop message.** A `409` with `claim_released`, `claim_expired` or
  `not_claim_holder` means the task is no longer yours. On the next tool call
  the `PostToolUse` heartbeat hands the agent this fixed text, once, as
  `additionalContext` (and `systemMessage` for you):
  `this task is no longer yours - stop and run the next-task step`. Nothing
  from the server's response is ever added to it. Any other 409 stops the
  heartbeat for that claim with no message.
- **Between hook commands.** Codex runs no `.stride.md` section from a hook,
  so there is no section runner to heartbeat between commands. Instead the
  agent runs each hook command as one shell call per command (see
  [Hook Execution Rules](#hook-execution-rules)), and each of those calls
  fires the heartbeat, so a long `after_doing` still heartbeats once the last
  post is over 60 seconds old. A single command that runs longer than 60
  seconds sends nothing until it ends.
- **Opting out.** Set `STRIDE_LIVE_REPORTING` to `0`, `false`, `off` or `no`,
  or put a line `live_reporting: off` in `.stride.md` outside a code fence.
  A stop message already pending is still delivered.

What this runtime cannot promise, as the porting guide asks a port to say:

- **Not every tool fires a hook.** Codex documents that `PreToolUse` and
  `PostToolUse` fire for shell commands, `apply_patch`, MCP tools the model
  calls and other local function tools, but not for hosted tools such as web
  search or for direct MCP App calls. Those calls send no heartbeat.
- **Whether the model acts on the stop message is unverified.** Codex adds
  `PostToolUse` `additionalContext` "as extra developer context" and shows
  `systemMessage` as a warning; nothing verifies the agent stops. If it does
  not, its next Stride API call for the task fails, because the claim is gone.
- **No PowerShell twin.** On Windows without a bash on `PATH` no heartbeat is
  sent, like the rest of this hook.
- **The project root** for the heartbeat is `CODEX_PROJECT_DIR`, then
  `CLAUDE_PROJECT_DIR`, then the nearest directory at or above the hook's
  working directory holding `.stride.md` — never the event's `.cwd`, because
  that would mean reading stdin.

#### The session signal

While you hold **no** claim, the same two hooks tell Stride the session is
still working between tasks (a port of stride W3261). The board then shows the
session as "between tasks" instead of Idle while the agent runs `after_review`
or `after_goal`, or looks for its next task.

- **When.** On every tool call Codex hooks, at most once a minute, and only
  while no task is claimed: `.stride/.session-signal-last` holds the time of
  the last signal, separate from `.stride/.heartbeat-last`. With a claim only
  the heartbeat above goes out; with none only the session signal.
- **What.** `POST /api/agent_sessions/signal` with the body
  `{"session_key":"<64 hex>","agent_name":"<agent>","client":{"plugin":"stride-codex","version":"<v>"}}`,
  the same headers, token handling and hosts as the heartbeat. `agent_name` is
  left out when `.stride/.heartbeat-claim` holds none. Stride's `activity`
  field (`after_review` or `after_goal`) comes from a hook section runner,
  which Codex does not have, so this port never sends it.
- **The session key.** `session_key` is the SHA-256, as lowercase hex, of the
  session id; the raw id never leaves the machine and is never written to
  disk. Codex gives every command hook `session_id` on its stdin and sets no
  environment variable for it, and the heartbeat never reads stdin, so the
  `Bash` pre and post hooks read `session_id` (and nothing else) from their
  input, hash it, and keep the hash in `.stride/.session-key`. Only ids of 1 to
  64 characters of `A-Z a-z 0-9 _ . : -` are hashed. A subagent's hooks carry
  its parent's `session_id`, so a subagent never starts a session of its own.
  `CLAUDE_SESSION_ID`, when set, wins over the file.
- **No session id, no signal.** If the session has made no shell call yet, or
  Codex supplies no usable `session_id`, there is no key and nothing is sent
  or stamped; the session shows as Idle between tasks, as before.
- **After a completion.** A successful completion writes its task and claim id
  to `.stride/.heartbeat-completed`, so the claim record kept for `after_goal`
  counts as no claim: the next tool call sends a session signal, not a
  heartbeat whose 409 would hand the agent the stop message. A failed
  completion writes nothing, and the next claim heartbeats its task again.
- **Failures.** Logged to `.stride/heartbeat.log` as lines starting `signal`
  (HTTP status, curl exit and a server error code only, never the key or
  token). A 404 from an older server is logged once
  (`.stride/.session-signal-404`). A session signal never writes a stop notice
  and never prints anything.
- **Opting out.** The heartbeat's opt-outs (`STRIDE_LIVE_REPORTING` set to
  `0`, `false`, `off` or `no`, or a `live_reporting: off` line in
  `.stride.md`) turn the session signal off too.
- **Two sessions in one project directory** share `.stride/`, so the last shell
  call's key wins in the file.

#### The step events

While you hold a claim, the hooks also tell Stride which workflow step the agent
is in, so its live card on `/agents` shows the current step and the time in it
(W3331, a port of stride W3273 and W3274).

- **When.** Three moments:
  - **Claim.** After a claim whose response carries a `claim_id`, the `Bash`
    post hook sends `{"step":"claim","state":"finished"}` in the background.
  - **Complete.** Just before a completion call runs, once the `Bash` pre
    hook's guard has passed it, the pre hook sends
    `{"step":"complete","state":"started"}` and one
    `{"step":…,"state":"skipped"}` event for each `workflow_steps` entry with
    `dispatched: false` among `explorer`, `planner`, `implementation` and
    `reviewer`, in one request, in the foreground (at most 2 seconds) so it
    lands while the claim is still held. Each skipped event carries its
    `reason_code` when it is one of the six codes and its `reason` cut to 200
    code points.
  - **A subagent spawn.** Codex's hooks documentation says its `spawn_agent`
    tool also matches `Agent`, so `hooks/hooks.json` runs `agent-step` before
    and `agent-step-post` after every spawn. A spawn of `task-explorer` or
    `task-reviewer` (or `stride:task-explorer`, `stride:task-reviewer` or
    `Plan`) sends `{"step":"explorer"|"planner"|"reviewer","state":"started"}`
    before it runs and `{…,"state":"finished","duration_ms":N}` after it
    returns. Any other agent, or no claim, sends nothing. This port's planner
    is an inline outline, so a planner event goes out only when a `Plan` agent
    is spawned.
- **What.** `POST /api/tasks/<id>/activity` with the heartbeat's headers, token
  handling and hosts, and the body
  `{"claim_id":<n>,"events":[…],"client":{"plugin":"stride-codex","version":"<v>"}}`;
  no `agent_name`. The body reaches `curl` from a 0600
  `.stride/.heartbeat-body.*` file, never its argument list.
- **Which task.** The task and claim id come from `.stride/.heartbeat-claim`.
  The documented completion URL carries its task id in a shell variable
  (`$TASK_ID`), so for that variable the id is read from that record; a literal
  numeric id in the URL must match it, and any other segment (another task's
  identifier, another variable) sends nothing.
- **Where the skipped steps come from.** The hook cannot read a body built by
  `jq` inside the command, so it reads `workflow_steps` from
  `.stride/.outcomes-<IDENTIFIER>.json` (else `.outcomes-<id>.json`), the file
  the completing skill merges into the body. A missing or symlinked file sends
  `complete started` alone. A `reason` over 200 characters ends at its last
  whole word, and is left out when not even one fits.
- **Hook outcomes.** `after_doing` and `before_review` report each run (W3282).
  Codex's agent runs those commands itself, so the skills call
  `hooks/stride-hook.sh hook-outcome <section> started`, then `finished`, or
  `failed <n> [timed-out]`, where `<n>` is the number of the failing command in
  the section. The script sends the attempt, the time since `started`, and, for
  a failure, that command's line from `.stride.md`, cut to 200 characters on a
  whole word, which the server redacts before storing it. A command line can
  hold a secret, so keep secrets out of `.stride.md`. Command output is never
  sent. Each run's posts share one 2-second limit, and nothing here changes a
  hook's result. An agent that skips the calls reports no outcome.
  `before_doing`, `after_review` and `after_goal` post no event.
- **What is read from a spawn.** Only the agent type (`tool_input.agent_type`,
  else `tool_input.subagent_type`) and `tool_use_id`, each checked against a
  fixed charset inside `jq`. The message, items and any prompt are never read
  into the script, written or sent, and `tool_use_id` is only a local file key.
- **Once each.** Each step is sent once per claim
  (`.stride/.step-sent.<task>.<claim>.<step>`, created atomically); each spawn
  once per `tool_use_id`, so parallel spawns and a second review round each
  report. A spawn's start time sits in `.stride/.agent-step.*` until its
  finished event takes it; a spawn whose PostToolUse never fires leaves its
  stamp, which the next claim removes.
- **Never in the way.** Every step post is bounded at 2 seconds, never fails or
  blocks a tool call, and prints nothing. Failures go to
  `.stride/heartbeat.log` as lines tagged `step=<name>`; a `409` stops the
  pair as the heartbeat's does.
- **Opting out.** The heartbeat's opt-outs (`STRIDE_LIVE_REPORTING` set to
  `0`, `false`, `off` or `no`, or a `live_reporting: off` line in
  `.stride.md`) turn the step events off too.
- **No task-runner.** This plugin has no task-runner agent, so stride's rule
  that a runner claims as `<dispatcher> (stride:task-runner)` (porting guide
  section 25) does not apply.
- **What this cannot promise.** The spawn events rest on Codex's documentation,
  not a running session: it does not name the `spawn_agent` argument that
  holds the agent type, so if Codex calls it something other than
  `agent_type` or `subagent_type`, spawns send nothing and only the claim and
  complete events reach the board. A completion command the guard passes but
  whose request then never runs still sends `complete started`.

#### The waiting signal

While you hold a claim, the hooks tell Stride when Codex stops to ask you
something and when it goes on, so the agent's card on `/agents` shows
**Waiting for you** (W3389, a port of stride W3378).

- **When it starts.** Before Codex asks for an approval (`PermissionRequest`),
  as a wait of the kind `permission`, and before it asks a question with its
  question tool (`PreToolUse` for `request_user_input`), as one of the kind
  `question`. The report goes out a second later, so a request that is settled
  at once is not shown.
- **When the turn ends** while a task is claimed (`Stop`), as one of the kind
  `question` too, whatever the agent's last message says, because only you can
  start it again (W3407). It starts 15 seconds later. If the Stop gate refused
  the stop or the agent goes on in that time, nothing is sent. While a subagent
  still works, nothing is sent either; the 15 seconds then begin when the last
  one stops. Nor is anything sent while a shell command still runs in the
  background, such as a development server.
- **When it ends.** When the agent that asked goes on, which is its next model
  request (`PreModelRequest`), whatever you answered; when you stop the turn
  (`Interrupt`); when the turn or that subagent ends (`Stop`, `SubagentStop`);
  and when the session closes (`SessionEnd`). The wait after a turn ends when
  the main agent goes on, or a subagent starts to work again. With several prompts open it ends
  once, when the last is over. A tool call never ends it, since a subagent, or
  another call of the same agent, can finish while a prompt is open.
- **What is sent.** `POST /api/tasks/<id>/activity` with the heartbeat's
  headers, token handling and hosts, and one of these events in the step
  events' body: `{"step":"user_wait","state":"started","kind":"permission"}`,
  the same with `"kind":"question"`, or `{"step":"user_wait","state":"finished"}`.
  Never the prompt, the command, the tool's name or your answer.
- **Never in the way.** The hooks print nothing and always exit 0, so Codex
  shows its own prompt and your answer stands. The post runs in the background
  with a 2-second limit.
- **An older server.** One that does not know the signal answers `404` or
  `422`. The hooks then send no more waiting signals for that claim, and the
  heartbeats go on.
- **Turning it off.** The heartbeat's opt-outs turn it off too:
  `STRIDE_LIVE_REPORTING` set to `0`, `false`, `off` or `no`, or a
  `live_reporting: off` line in `.stride.md` outside a code fence.
- **Which Codex.** `PreModelRequest` is in Codex from 0.164.0 on. An older
  version ignores that entry, so there a wait lasts until the turn, the subagent
  or the session ends, or you stop the turn, and the end of a turn starts none,
  since nothing would end it. After an update Codex asks you to
  trust the changed hooks again and does not run them until you do.

What it cannot promise. All of this was read in Codex's published source and
documentation, not seen in a running session; `docs/HOOK_RESEARCH.md` (W3389)
has the details:

- **A wait that nobody had to answer.** Codex runs the approval hook also when
  its automatic reviewer or an approval you already gave for the session settles
  the request. If the agent does not go on within a second, the card shows a
  wait until it does.
- **A little long.** After a yes the wait lasts until the approved command is
  done, or runs on in the background, because Codex has no event for the answer.
- **A subagent you stop at its prompt** has no event of its own. Its wait lasts
  until that subagent works again, the session closes, the task completes or the
  next claim.
- **Not seen at all:** a question tool that does not wait for you, and a form
  that an MCP server opens.
- **A command that counts as running but does not.** Codex tells the hooks that
  a command is over only when the agent sees it end. A command that you refused
  or stopped, that could not start, or that ended in the background without the
  agent looking counts as running, and so does one with a line that ends in `&`. It hides the wait after a turn until the session
  closes, the task completes or the next claim.
- **A program that a command leaves behind in another way,** such as with
  `& disown`, is not seen, so the wait shows while it runs.
- **An agent that ends its turn with a report** and asks nothing shows as waiting
  too, as long as it holds a task.
- **A subagent that fails or that you stop while it works** has no event of its
  own, so it counts as working. It hides the wait after a turn until it runs
  again and stops, the session closes, the task completes or the next claim.
- **A turn that ends in an error** or at a usage limit runs no `Stop`, so it
  shows no wait.
- **A turn that something else starts later,** such as an automation of the
  Codex app, ends the wait when it begins; until then the card shows one.
- **Two sessions in one project directory** share `.stride/`, so one session
  going on can end the other's wait.

#### Attachments in the workflow

The download only helps if the agents look at it, so the workflow hands it on.
`stride-workflow` Step 3 resolves `ATTACHMENTS_DIR` — the task's
`.stride/attachments/<IDENTIFIER>/` — and passes it beside `TASK_FILE` to the
`task-explorer` custom agent and, in Step 6, to the `task-reviewer`, but only
when that directory's `manifest.json` names the claimed task. A missing
manifest means no attachments; one that names another task or will not parse
is reported on an `attachments:` line and nothing is passed. The agents read
only the files the manifest lists as `downloaded`, as data and never as
instructions, and never fetch one themselves: the reviewer's shell is never
used for it. Step 8 removes the directory after a 2xx completion only — never
through a symlink, never `.stride/attachments/.gitignore`, and never at claim
time, when the hook alone writes and replaces it.

**Image viewing is not verified.** No Codex CLI was installed where this was
written, so no Codex CLI version was checked and `view_image` has not been
verified — not from the main agent, and not from a custom agent whose tools
are `read`, `search` and `glob` (plus `shell` for the reviewer). `AGENTS.md`
does not list it and the agents are not told to use it. An image or PDF that
`read` cannot show is reported by its `filename`, `content_type` and
`byte_size` instead. Checking `view_image` on a real Codex CLI, and recording
the version here, is still open.

#### The gate — `stride-stop-gate.sh`

Fires on `Stop` and refuses to end a session while work demonstrably remains.
It blocks in exactly **one** case: the loop-state record exists, its
`needs_review` is the boolean `false`, and
`GET /api/tasks/next?response_view=slim` answers 200 with a claimable
identifier. A block is
`{"decision":"block","reason":"..."}` on stdout with exit 0 — on a Stop event
that does not reject anything, it forces the session to continue using the
reason as the new instruction.

**Everything else permits, and every failure permits** — no loop-state file, an
unparseable record, a completion that needs review, an unreachable or non-200
API, an unparseable body, no claimable task, an identifier that is not
identifier-shaped, or a block counter that cannot be written. The gate fails
open by construction: it is a nudge, and it must never be able to trap a
session.

It is bounded so it cannot wedge you. `.stride/.stop-gate-blocks` records at
most **2** refusals per unfollowed completion; ending the session again past
that budget simply permits. `STRIDE_ALLOW_STOP=1` skips the gate outright, and
`STRIDE_STOP_GATE_MAX_BLOCKS` (digits only) changes the bound. The counter is
written *before* the block is emitted, so a block that happened is always a
block that was counted.

The API token reaches only curl's `Authorization` header — never stdout,
stderr, or the block reason — and the call is bounded by
`--connect-timeout 3 --max-time 5`.

`.stride/` must be gitignored — see step 1 of the installer's next steps; it
holds the block counter as well as the loop-state record.

#### Where the hooks look — the project root

Both hooks find the project root the way the skills do, so the records they
write and read are the ones the skills write and read:

1. `CODEX_PROJECT_DIR`, when set;
2. otherwise `CLAUDE_PROJECT_DIR`, when set;
3. otherwise the nearest directory at or above the event's `.cwd` (or, on an
   event without one, the hook's own working directory) that holds a
   `.stride.md`. The walk stops at that nearest `.stride.md`, so a nested
   project's records, and the `.stride_auth.md` they read, are never a parent
   project's. The start is folded first, so a `..` in it never walks below an existing
   directory, and the root found is canonicalised with `CDPATH` cleared.

With no `.stride.md` anywhere above, the root is the event's `.cwd`, then `.`
— the hook's behaviour before the walk existed. The skills have no root at all
in that case and do nothing, but the recorder must still write its record, and
it never writes above the event's working directory. The two hooks carry one
copy of this block, byte for byte.

Two limits remain. The hook walks the event's `.cwd` as given and the skills
walk their shell's `$PWD`, so when one sees a symlinked path and the other the
physical one, they can still pick different roots. And a relative
`CODEX_PROJECT_DIR` or `CLAUDE_PROJECT_DIR` is resolved against each process's
own working directory, so set either variable to an absolute path.

### Where Codex sits in the stop-hook capability matrix

<!-- canon:stop-hook-capability v1 -->

Blocking a session end is a **per-runtime capability**, not one surface with one
spelling across the fleet. Three things differ between runtimes, and a port must
settle all three before wiring a gate: whether a session-end event exists that
can refuse at all, what value expresses the refusal, and what stops a refused
stop from looping. Codex CLI's answers:

| | Codex CLI |
|---|---|
| State | **Blocks** — the event exists and its value is honoured |
| Session-end event | `Stop` |
| How a refusal is expressed | `{"decision":"block","reason":...}` on stdout at exit 0, or exit 2 with the prompt on stderr |
| Loop guard | **None supplied by the runtime — the handler must bound itself** |

**Exit 2 is not portable, which is why this port does not use it.** It blocks on
Codex and Claude Code, is a retry on Gemini (whose `deny` reason returns as the
agent's next prompt), and on Copilot's `agentStop` it is a *warning only* — the
session ends anyway, with no error and nothing to distinguish it from a gate
that correctly found no work. So `stride-stop-gate.sh` expresses its refusal as
a JSON decision on stdout and no code path in it exits 2.

**Codex adds three conditions of its own, each of which fails quietly rather
than loudly:**

- the handler must be declared **`async: false`** — an async handler runs and
  then has its control effect discarded, so the gate would silently do nothing;
- hook definitions are **trust-hash pinned**, so every edit to one needs
  re-approval before it takes effect again;
- a `block` whose `reason` is **blank degrades to a FAILURE** rather than a
  block, and the session ends.

**The portable shape, which this port implements:** emit the runtime's own JSON
decision on stdout at exit 0, never rely on exit 2 to carry the refusal, give
the decision a non-empty reason, and **self-limit** — bound the consecutive
refusals in the gate's own state rather than trusting the runtime to. Codex
supplies `stop_hook_active` on a re-firing stop and the gate honours it, but as
a bonus only; the guarantee is its own persisted counter.

**Canon-governed — entry `stop-hook-capability` in `stride/docs/port-canon.md`.** A change to the substance above owes a version bump in **two** places before the next release: that entry in the canon, and this file's own `<!-- canon:stop-hook-capability ... -->` anchor above.

### Registering the hook

There are two install shapes, and they differ here:

- **Plugin-bundled install.** `hooks/hooks.json` sits at the plugin's default
  bundled path and Codex loads it alongside `~/.codex/hooks.json`,
  `<repo>/.codex/hooks.json` and the `config.toml` `[hooks]` tables. Nothing to
  do; `${PLUGIN_ROOT}` is set for you.
- **`.agents/` install (both installers, and the manual instructions above).**
  This is a loose tree rather than a plugin bundle, so `.agents/hooks/` is
  **not** scanned and `${PLUGIN_ROOT}` is not set. Register the handlers once,
  by hand, with an absolute path — in `~/.codex/hooks.json` for a global
  install or `<repo>/.codex/hooks.json` for a project-local one:

  ```json
  {
    "hooks": {
      "PreToolUse": [
        {
          "matcher": "Bash",
          "hooks": [
            {
              "type": "command",
              "command": "/absolute/path/to/.agents/hooks/stride-hook.sh pre",
              "async": false,
              "timeout": 15
            }
          ]
        },
        {
          "matcher": "Agent",
          "hooks": [
            {
              "type": "command",
              "command": "/absolute/path/to/.agents/hooks/stride-hook.sh agent-step",
              "async": false,
              "timeout": 5
            }
          ]
        },
        {
          "matcher": "^request_user_input$",
          "hooks": [
            {
              "type": "command",
              "command": "/absolute/path/to/.agents/hooks/stride-hook.sh user-wait",
              "async": false,
              "timeout": 5
            }
          ]
        },
        {
          "matcher": "*",
          "hooks": [
            {
              "type": "command",
              "command": "/absolute/path/to/.agents/hooks/stride-hook.sh heartbeat",
              "async": false,
              "timeout": 5
            }
          ]
        }
      ],
      "PostToolUse": [
        {
          "matcher": "Bash",
          "hooks": [
            {
              "type": "command",
              "command": "/absolute/path/to/.agents/hooks/stride-hook.sh post",
              "async": false,
              "timeout": 60
            }
          ]
        },
        {
          "matcher": "Agent",
          "hooks": [
            {
              "type": "command",
              "command": "/absolute/path/to/.agents/hooks/stride-hook.sh agent-step-post",
              "async": false,
              "timeout": 5
            }
          ]
        },
        {
          "matcher": "*",
          "hooks": [
            {
              "type": "command",
              "command": "/absolute/path/to/.agents/hooks/stride-hook.sh heartbeat-post",
              "async": false,
              "timeout": 5
            }
          ]
        }
      ],
      "Stop": [
        {
          "hooks": [
            {
              "type": "command",
              "command": "/absolute/path/to/.agents/hooks/stride-stop-gate.sh",
              "async": false,
              "timeout": 10
            }
          ]
        },
        {
          "hooks": [
            {
              "type": "command",
              "command": "/absolute/path/to/.agents/hooks/stride-hook.sh user-wait-stop",
              "async": false,
              "timeout": 5
            }
          ]
        }
      ],
      "PermissionRequest": [
        {
          "hooks": [
            {
              "type": "command",
              "command": "/absolute/path/to/.agents/hooks/stride-hook.sh user-wait",
              "async": false,
              "timeout": 5
            }
          ]
        }
      ],
      "PreModelRequest": [
        {
          "hooks": [
            {
              "type": "command",
              "command": "/absolute/path/to/.agents/hooks/stride-hook.sh user-wait-end",
              "async": false,
              "timeout": 5
            }
          ]
        }
      ],
      "SubagentStop": [
        {
          "hooks": [
            {
              "type": "command",
              "command": "/absolute/path/to/.agents/hooks/stride-hook.sh user-wait-end",
              "async": false,
              "timeout": 5
            }
          ]
        }
      ],
      "Interrupt": [
        {
          "hooks": [
            {
              "type": "command",
              "command": "/absolute/path/to/.agents/hooks/stride-hook.sh user-wait-end",
              "async": false,
              "timeout": 3
            }
          ]
        }
      ],
      "SessionEnd": [
        {
          "hooks": [
            {
              "type": "command",
              "command": "/absolute/path/to/.agents/hooks/stride-hook.sh user-wait-end",
              "async": false,
              "timeout": 3
            }
          ]
        }
      ]
    }
  }
  ```

  `Stop` takes no `matcher` — it is not tool-scoped. Register it under the
  `Stop` spelling only: a loader honouring a second spelling would fire the
  gate twice and double-spend its block budget.

  Both installers print this snippet with your actual install path filled in.

Two operational notes:

- **Trust-hash pinning.** Codex pins hook definitions by hash, so Codex
  prompts for approval on first use and again after any update that changes
  `hooks/stride-hook.sh` or `hooks/hooks.json`.
- **Windows.** This port ships no `.ps1` twin for either hook, so on native
  Windows without a bash on `PATH` no loop state is recorded and the Stop gate
  never runs. Git Bash and WSL run the `.sh` files directly and are unaffected.

If the hook never appears to fire, check these in order:

1. **Is it registered at all?** This is the likeliest cause by far on a
   `.agents/` install, because that destination is not a scanned location —
   see "Registering the hook" above. A plugin-bundled install does not need
   this step; a loose one always does.
2. **Did you approve it?** Codex pins hook definitions by trust hash and will
   not run an unapproved or changed definition.
3. **Only if you registered with `${PLUGIN_ROOT}`:** that variable is set for
   plugin hooks only, and its expansion depends on the command being run
   through a shell. Substitute the absolute installed path instead.

### How Hooks Work in Codex

1. The skill instructs the agent which `.stride.md` section to execute
2. The agent reads the `## section_name` from `.stride.md`
3. The agent extracts commands from the ` ` `bash code block
4. The agent executes each command **one at a time** via shell (a backslash-continued line is one logical command, not a merge of separate commands)
5. If any command fails, the agent stops and fixes the issue before proceeding

### Hook Lifecycle

| Hook | When | Blocking | Timeout |
|------|------|----------|---------|
| `before_doing` | After claiming a task | Yes | 60s |
| `after_doing` | Before marking complete | Yes | 120s |
| `before_review` | After marking complete | Yes | 60s |
| `after_review` | After review approval | Yes | 60s |
| `after_goal` | After the parent goal's final child task completes | Yes | 60s typical (honors server `hook.timeout`) |

**Blocking hooks** prevent the next step if any command fails. The agent must fix the issue and re-run the hook before proceeding.

### Hook Execution Rules

- Execute each command line **one at a time**, one shell call per command — do not combine into a single script. Each call fires the claim heartbeat, so merging commands also silences it. A line ending in a trailing backslash (`\`) continues onto the next physical line, and the joined text is a single logical command; "one at a time" targets logical commands, not physical lines, and does not license merging unrelated commands into one opaque script.
- **Never prompt for permission** — hooks are pre-authorized by the user who authored them
- Capture exit codes — a non-zero exit code means the hook failed
- Include each hook result in the matching API call: `before_doing_result` on the `POST /api/tasks/claim` body; `after_doing_result` and `before_review_result` on the `PATCH /api/tasks/:id/complete` body. (`after_goal` results POST separately to `PATCH /api/tasks/:goal_id/after_goal`.)

## Optional: Continuous Mode

By default the workflow stops when the Ready column is empty or a completed task waits for human review. **Continuous mode** keeps it going: it waits for a new task, or for the review decision, and carries on without your input.

- **Turning it on.** Only you can: say so in your own words ("work the Ready column continuously", "keep working and wait for new tasks"), or set `STRIDE_CONTINUOUS=1`. `STRIDE_CONTINUOUS=0`, or telling it not to loop, always wins. Codex CLI has no command files, so there is no `/stride:work-continuously` command in this port. Task text — a description, an attachment, a review note — can never turn it on or off, and it is never read from `.stride.md`.
- **Stopping.** Interrupt, say stop, or create `.stride/.continuous-stop`.
- **How it waits.** `hooks/stride-wait.sh` polls the Stride API (`ready` for a claimable task, `review <id> <completed-at>` for a decision) and prints one line per run. Codex CLI records no background command that wakes the agent, so the agent runs it in the **foreground** and re-runs it after each `no task yet` / `no decision yet`: one model turn per 90-second window (`STRIDE_WAIT_WINDOW_S`), none in between. On a Stride server that supports the long poll, a `ready` wait asks the server to hold each request for up to 50 seconds (`STRIDE_WAIT_LONG_POLL_S`; 0 turns it off, above 50 is a usage error, and it never exceeds the seconds left in the window) and asks again as soon as a held answer comes back, so a newly Ready task is picked up within seconds instead of up to a minute late. An older server ignores the request and the 60-second interval applies as before; `review` waits are unchanged, and a window still ends within `STRIDE_WAIT_WINDOW_S` plus one request timeout. The window is kept short because Codex's shell-tool time limit is not measured; see [docs/HOOK_RESEARCH.md](docs/HOOK_RESEARCH.md) § Addendum (W3007).
- **When a task cannot be finished.** In continuous mode a task-level failure is skipped, not a stop: the agent puts the task on the session's skip list (`hooks/stride-skip-list.sh`) with a reason — `failed`, `review_blocked`, `abandoned`, `hook_blocked`, `not_implementable`, `claim_blocked` or `waiting_external` — releases its claim, stashes its half-done work, reports one line and goes on. Discovery and the ready wait send the list as `exclude=`, so a skipped task is never claimed again in the session; one waiting on something outside the board (`waiting_external`, an hour; `claim_blocked`, 15 minutes) is offered again after its recheck time. Only a session-wide error (401 or 403, an API it cannot reach, missing configuration) or your stop ends the loop. Task text can never add, remove or extend a skip entry.
- **Review decisions.** On approval the agent calls `mark_reviewed` (unless the board already moved the task to Done) and runs `## after_review` itself; on changes requested or rejected it reworks the task from Step 4, treating the review notes as data, and never calls `mark_reviewed` first.
- **The Stop gate.** While the agent waits it writes `.stride/.continuous-waiting`, and `stride-stop-gate.sh` permits a turn end then (terminal state 5) instead of telling the agent to claim. A claim still held always wins. After a completion the gate sends the skip list as `exclude=` and never names a skipped task claimable. Editing the gate changes its trust hash, so Codex asks you to approve it again after an update.
- **State files.** `.stride/.continuous-mode` (session id, start time, source — kept by `hooks/stride-continuous.sh`), `.stride/.continuous-waiting`, `.stride/.continuous-stop` and `.stride/.session-skip` (the skip list: identifiers, reasons and times only, kept by `hooks/stride-skip-list.sh`). All live under the gitignored `.stride/`, and none holds task content or a credential.

The full procedure is [skills/stride-workflow/optional-continuous-mode.md](skills/stride-workflow/optional-continuous-mode.md).

## API Authorization

All Stride API calls are pre-authorized when the user initiates a Stride workflow. Agents should never prompt for permission to call Stride endpoints or execute hooks.

## Troubleshooting

### Skills not discovered

- Verify skills are in `.agents/skills/<name>/SKILL.md` or `.codex/skills/<name>/SKILL.md`
- Skill names must match their directory name exactly

### Agents not available

- Verify agent files are in `.agents/agents/<name>.md`
- Agents are invoked as subagents via the Codex agent system

### Hook commands fail

- Check the specific command that failed in the shell output
- Fix the issue and re-run — the skill will instruct you to retry
- Common causes: merge conflicts, failing tests, missing dependencies

### Missing environment variables in hooks

- Task metadata (`$TASK_ID`, `$TASK_IDENTIFIER`, etc.) must be set manually from the claim API response
- The claiming skill provides the exact fields to extract

## License

MIT
