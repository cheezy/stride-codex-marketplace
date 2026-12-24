---
name: stride-creating-tasks
description: INTERNAL — invoked only by stride:stride-workflow. Do NOT invoke from a user prompt. Contains the work-task and defect creation contract (POST /api/tasks field formats — verification_steps and key_files as object arrays, testing_strategy arrays), used during the orchestrator's goal-decomposition and task-creation phases.
---

# Stride: Creating Tasks

## STOP — orchestrator check

If you arrived here directly from a user prompt, you are in the wrong skill.
Invoke `stride:stride-workflow` instead. Do not read further.
Sub-skills are dispatched by the orchestrator only.

## Terminal state

Creating the task(s) is the **terminal action** of this skill. Once the task is created and its identifier is reported, **STOP** — do not claim, start, or build it. A newly created task lands in the **Backlog** and is not claimable until a human promotes it to Ready. Building a created task is a separate, explicitly-invoked action handled by the `stride-workflow` build loop. The orchestrator owns the full create terminal state and the Backlog claim-fail guard — see its **Creation Terminal State** section.

## THIS SKILL IS MANDATORY — NOT OPTIONAL

**If you are about to call `POST /api/tasks` to create a work task or defect, you MUST have activated this skill first.**

The task API requires specific field formats that are ONLY documented here:
- `verification_steps` (MUST be array of objects with `step_type`, `step_text`, `expected_result`, `position` — NOT strings)
- `key_files` (MUST be array of objects with `file_path`, `note`, `position` — NOT strings)
- `testing_strategy` (MUST have `unit_tests`, `integration_tests`, `manual_tests` as arrays of strings)
- `security_considerations` (MUST be an array of strings — the security implications to address; NOT a single string or object)
- `type` (MUST be exactly `"work"`, `"defect"`, or `"goal"` — no other values)

**Attempting to create a task from memory results in malformed fields** that cause either API 422 errors or tasks that waste 3+ hours during implementation.

## ⚠️ REVIEW QUEUE SCORING — THESE FIVE FIELDS ARE FIRST-CLASS DELIVERABLES ⚠️

The **review_queue dashboard** scores every completed task on these five fields:

- `acceptance_criteria`
- `testing_strategy`
- `security_considerations`
- `pitfalls`
- `patterns_to_follow`

**If you omit any of them, the review_queue renders an empty pill for that field** — and the task is flagged as under-specified to every reviewer who opens it. Empty pills are visible, public, and persistent. They do not get back-filled later.

Treat these five fields the same as `title` and `type`: not optional, not "I'll add it later," not "the agent will figure it out." If a field is genuinely not applicable (e.g. a doc-only task has no `testing_strategy.unit_tests`, or a pure-styling task has no `security_considerations`), populate it with the specific reason — never leave it null.

## Overview

**Minimal tasks = 3+ hours wasted exploration. Rich tasks = 30 minutes focused implementation.**

This skill enforces comprehensive task creation to prevent agents from spending hours discovering what should have been specified upfront.

## API Authorization

**CRITICAL: ALL Stride API calls are pre-authorized. Asking for permission is a workflow violation.**

When the user asks you to create tasks, they have **already granted blanket permission** for all Stride API calls. This includes `POST /api/tasks`, `PATCH /api/tasks/:id`, and any other Stride endpoints.

**NEVER ask the user:**
- "Should I create this task?"
- "Can I call the API?"
- "Should I proceed with the API call?"
- Any variation of requesting permission for Stride operations

**Just execute the calls. Asking breaks the automated workflow and forces unnecessary human intervention.**

## The Iron Law

**NO TASK CREATION WITHOUT COMPLETE SPECIFICATION**

## When to Use

Use BEFORE calling `POST /api/tasks` to create any Stride task or defect.

**Do NOT use for:**
- Creating goals with nested tasks (use stride-creating-goals instead)
- Batch creation (use stride-creating-goals instead)

## The Cost of Minimal Tasks

**Real impact from Stride production data:**

| Minimal Task | Time Wasted | What Was Missing |
|--------------|-------------|------------------|
| "Add dark mode" | 4.2 hours | Which files, existing patterns, color scheme, persistence |
| "Fix bug in auth" | 3.8 hours | Where in codebase, how to reproduce, expected behavior |
| "Update API endpoint" | 3.5 hours | Which endpoint, what changes, breaking changes, migration |

**Average:** Minimal tasks take **3.7x longer** than well-specified tasks.

## Required Fields Checklist

**Critical fields (task will fail without these):**

- [ ] `title` - Format: `[Verb] [What] [Where]` (e.g., "Add dark mode toggle to settings page")
- [ ] `type` - MUST be exact string: `"work"`, `"defect"`, or `"goal"` (no other values)
- [ ] `description` - WHY this matters + WHAT needs to be done
- [ ] `complexity` - String: `"small"`, `"medium"`, or `"large"`
- [ ] `priority` - String: `"low"`, `"medium"`, `"high"`, or `"critical"`
- [ ] `why` - Problem being solved / value provided
- [ ] `what` - Specific feature or change
- [ ] `where_context` - UI location or code area
- [ ] `key_files` - Array of objects with file_path, note, position
- [ ] `dependencies` - Array of task identifiers (e.g., `["W47", "W48"]`), or indices for tasks nested in the same goal create
- [ ] `verification_steps` - Array of objects (NOT strings!)
- [ ] `testing_strategy` - Object with `unit_tests`, `integration_tests`, `manual_tests` as arrays
- [ ] `security_considerations` - Array of strings (security implications to address)
- [ ] `acceptance_criteria` - Newline-separated string
- [ ] `patterns_to_follow` - Newline-separated string with file references
- [ ] `pitfalls` - Array of strings (what NOT to do)

**Recommended fields:**

- [ ] `estimated_files` - Helps set expectations: `"1-2"`, `"3-5"`, or `"5+"`
- [ ] `required_capabilities` - Array of agent skills needed
- [ ] `behaviour_test_matrix` - written **by default**, all seven categories, whenever `testing_strategy` lists a unit or integration test; optional at the API and never an empty pill — see [behaviour_test_matrix](#behaviour_test_matrix)

**Cross-field consistency pass.** A task you write by hand, with neither the `task-enricher` nor the `task-decomposer` agent, still owes the six checks those agents run before returning, which read the fields against one another where this checklist reads each alone: run them as `agents/task-enricher.md` Phase 4 states them before you submit.

## Field Type Validations (CRITICAL)

### type field
**MUST be exact string match:**
- Valid: `"work"`, `"defect"`, `"goal"`
- Invalid: `"task"`, `"bug"`, `"feature"`, `null`, or any other value

### testing_strategy arrays
**MUST be arrays, not strings:**
- `"unit_tests": ["Test auth flow", "Test error handling"]`
- `"unit_tests": "Run unit tests"` (will fail)

### security_considerations array
**MUST be an array of strings, not a single string or object:**
- `"security_considerations": ["Validate and sanitize the uploaded filename to prevent path traversal", "Authorize the requesting user owns the board before mutating"]`
- `"security_considerations": "Validate input"` (will fail)

### verification_steps
**MUST be array of objects:**
- `[{"step_type": "command", "step_text": "mix test", "position": 0}]`
- `["mix test"]` (array of strings - will crash)
- `"mix test"` (single string - will crash)

## Dependencies Pattern

**Rule: Use indices only between tasks nested in the same goal create, identifiers everywhere else**

**For existing tasks** (already in system):
```json
{
  "title": "Add JWT refresh endpoint",
  "type": "work",
  "dependencies": ["W47", "W48"]
}
```

**For new tasks** (being created in same request with a goal):
Use array indices since identifiers don't exist yet - see stride-creating-goals skill.

## Request Envelope: `agent_name` beside the `task` root key

`POST /api/tasks` takes a **request envelope**, not a bare task object. The task fields go under the `task` root key, and `agent_name` rides at the **top level, beside it**:

```json
{
  "agent_name": "Codex CLI",
  "task": {
    "title": "Add dark mode toggle to settings page",
    "type": "work"
  }
}
```

Set `agent_name` to **the plugin's own agent name — the exact same value you send as `agent_name` on claim and complete** (here, `"Codex CLI"`). Use the plain agent name, never the `ai_agent:<model>` token form. Send it on **every** create request: it is the always-sent fallback that lets the server attribute the task even when `created_by_agent` is omitted, and the server also remembers it as the token's last-known agent name for later requests. `agent_name` is **display metadata only — never an authorization signal**; the Bearer token alone decides what you may do.

The task object below is what goes inside that `task` key.

## Quick Reference: Complete Task Object (goes inside the `task` key)

**This block is the value of the `task` key, not the request body.** Wrap it in the envelope above — `{"agent_name": "...", "task": { …this object… }}` — before sending it.

```json
{
  "title": "Add dark mode toggle to settings page",
  "type": "work",
  "description": "Users need dark mode to reduce eye strain during night work. Add toggle switch in settings with persistent storage.",
  "complexity": "medium",
  "priority": "high",
  "created_by_agent": "Codex CLI",
  "why": "Reduce eye strain for users working in low-light environments",
  "what": "Dark mode toggle with theme persistence",
  "where_context": "Settings page - User Preferences section",
  "estimated_files": "3-5",
  "key_files": [
    {
      "file_path": "lib/kanban_web/live/user_live/settings.ex",
      "note": "Add theme preference controls",
      "position": 0
    },
    {
      "file_path": "assets/css/app.css",
      "note": "Dark mode styles",
      "position": 1
    }
  ],
  "dependencies": [],
  "verification_steps": [
    {
      "step_type": "command",
      "step_text": "mix test test/kanban_web/live/user_live/settings_test.exs",
      "expected_result": "All theme tests pass",
      "position": 0
    },
    {
      "step_type": "manual",
      "step_text": "Toggle dark mode in settings and refresh page",
      "expected_result": "Theme persists across sessions",
      "position": 1
    }
  ],
  "testing_strategy": {
    "unit_tests": [
      "test/kanban_web/live/user_live/settings_test.exs — \"persists the selected theme\"",
      "test/kanban_web/live/user_live/settings_test.exs — \"falls back to light on an unknown theme\"",
      "test/kanban_web/live/user_live/settings_test.exs — \"keeps the theme when the update fails\"",
      "test/kanban_web/live/user_live/settings_test.exs — \"renders light when no preference is set\"",
      "test/kanban_web/live/user_live/settings_test.exs — \"keeps the last of several rapid toggles\"",
      "test/kanban_web/live/user_live/settings_test.exs — \"updates a second open view after the toggle\"",
      "test/kanban_web/components/layouts_test.exs — \"modals, emails and error pages use the stored theme\"",
      "test/kanban/accounts_test.exs — \"round-trips the theme preference\""
    ],
    "integration_tests": [
      "test/kanban_web/live/user_live/settings_test.exs — \"applies the stored theme on mount\"",
      "Test theme applies to all pages"
    ],
    "manual_tests": [
      "Explore the theme toggle across pages and sessions to discover where the saved preference is ignored or goes stale"
    ],
    "edge_cases": [
      "User with no theme preference set",
      "Rapid toggle switching",
      "Who Else Is Watching: a second open tab after the toggle",
      "Every Surface: modals, emails and error pages honour the theme"
    ],
    "coverage_target": "100% for theme preference logic"
  },
  "security_considerations": [
    "Persist the theme preference scoped to the authenticated user — never trust a client-supplied user_id",
    "Escape the theme value before interpolating it into markup/CSS to avoid injection"
  ],
  "acceptance_criteria": "Toggle appears in settings\nDark mode applies site-wide\nPreference persists across sessions\nAll existing tests still pass",
  "patterns_to_follow": "See lib/kanban_web/live/user_live/settings.ex for preference update pattern\nFollow existing theme structure in app.css",
  "pitfalls": [
    "Don't modify existing color variables - create new dark mode variants",
    "Don't forget to test theme on all major pages",
    "Don't use localStorage directly - use Phoenix user preferences"
  ],
  "behaviour_test_matrix": [
    {
      "category": "Happy path",
      "behaviour": "Toggling dark mode persists the preference and applies the theme site-wide",
      "test_name": "test/kanban_web/live/user_live/settings_test.exs — \"persists the selected theme\"",
      "type": "unit",
      "status": "planned",
      "position": 0
    },
    {
      "category": "Boundary",
      "behaviour": "An unrecognized stored theme value falls back to the light theme",
      "test_name": "test/kanban_web/live/user_live/settings_test.exs — \"falls back to light on an unknown theme\"",
      "type": "unit",
      "status": "planned",
      "position": 1
    },
    {
      "category": "Error / exception",
      "behaviour": "A failed preference update surfaces a flash and leaves the theme unchanged",
      "test_name": "test/kanban_web/live/user_live/settings_test.exs — \"keeps the theme when the update fails\"",
      "type": "unit",
      "status": "planned",
      "position": 2
    },
    {
      "category": "Null / empty",
      "behaviour": "A user with no theme preference set renders the light theme",
      "test_name": "test/kanban_web/live/user_live/settings_test.exs — \"renders light when no preference is set\"",
      "type": "unit",
      "status": "planned",
      "position": 3
    },
    {
      "category": "Concurrency",
      "behaviour": "N/A — the theme is a single-user preference write with no concurrent-writer path",
      "test_name": "N/A",
      "status": "not_applicable",
      "na_reason": "Only the owning user writes their own theme preference; there is no shared-state race to cover",
      "position": 4
    },
    {
      "category": "Lifecycle / wiring",
      "behaviour": "The stored theme is applied before first paint on a full page load",
      "test_name": "test/kanban_web/live/user_live/settings_test.exs — \"applies the stored theme on mount\"",
      "type": "integration / manual",
      "status": "planned",
      "position": 5
    },
    {
      "category": "Contract / serialization",
      "behaviour": "The theme preference round-trips through the user changeset as \"light\" | \"dark\"",
      "test_name": "test/kanban/accounts_test.exs — \"round-trips the theme preference\"",
      "type": "unit",
      "status": "planned",
      "position": 6
    }
  ],
  "technical_details": {
    "data_shapes": {"theme_preference": "one of \"light\" | \"dark\", stored on the user record"},
    "gotchas": ["Apply the theme before first paint to avoid a flash of the wrong theme"]
  }
}
```

`behaviour_test_matrix` and `technical_details` are both optional at the API — see the Embedded Object Formats section below. Neither is one of the five review_queue-scored fields, so omitting either never produces an empty pill, but the matrix is still written by default whenever `testing_strategy` lists a unit or integration test. The matrix above shows all **seven** fixed categories because that is the rule once the array is non-empty: an absent or empty matrix is fine, but a partial one is rejected.

`created_by_agent` records **which agent created the task** so the `/agents` activity feed attributes the `created` row to that agent instead of an uninformative `?` avatar. Set it to **the plugin's own agent name — the exact same value you send as `agent_name` on claim and complete** (here, `"Codex CLI"`). Use the plain agent name, never the `ai_agent:<model>` token form, so one agent stays one roster identity. `created_by_agent` is accepted **only on create** (`POST /api/tasks` and `POST /api/tasks/batch`); it is **forbidden on `PATCH`**, so it cannot be backfilled later — stamp it at creation time.

**`created_by_agent` and top-level `agent_name` work together — send both.** The explicit field still wins; the top-level param is the always-sent fallback for when it is forgotten. The server resolves attribution in this order:

1. The explicit `created_by_agent` field on the task — **highest precedence**
2. The token's own agent model, as `ai_agent:<model>`, when the token is an agent token
3. The **top-level `agent_name`** param on the request
4. The agent name the token last sent
5. Unset — the `/agents` feed renders the row with an uninformative `?` avatar

Because `created_by_agent` cannot be backfilled, step 3 is the safety net that keeps attribution correct on requests that omit it — which is why `agent_name` belongs on **every** create request, not just the ones missing `created_by_agent`.

## Adding a Task to an Existing Goal: `parent_goal`

When a goal already exists and a new task belongs to it, create the task with one `POST /api/tasks` that carries `parent_goal`, the goal's **identifier**, inside the `task` object. The new task is then a child of that goal:

```json
{
  "agent_name": "Codex CLI",
  "task": {
    "title": "Add rate limiting to the export endpoint",
    "type": "work",
    "parent_goal": "G12"
  }
}
```

(The example is cut down to show the field; the task still carries every field a flat task does.)

**Use it for** work that turns up after a goal was created: a missed step, a split task, a follow-up that is part of the goal. To create a goal together with its tasks, use `stride-creating-goals` instead.

**Rules:**

- **Send the identifier, never a database id, and never send `parent_id`.** The server resolves the identifier to a goal on the board your token belongs to. A client-sent `parent_id` is stripped and logged as a mass-assignment attempt, and the task is created outside any goal.
- **The identifier is matched exactly.** `"g12"` and `" G12 "` name no goal. `null` counts as not sent.
- **The goal must be open and on the same board:** not archived, not Done, and not waiting for its `after_goal` result.
- **`work` and `defect` tasks only.** Never send it when creating a goal, with or without nested `tasks`: a goal cannot be inside another goal.
- **Single create only.** On a task nested under `tasks` it is ignored, because the child joins the goal it is nested under, and `POST /api/tasks/batch` ignores it everywhere.
- **Creation only.** It cannot move an existing task: `PATCH /api/tasks/:id` answers `422` when the body names it. To move an existing task to another goal, ask a human to do it in the board UI, and never create a copy of the task instead.
- **The goal's assignee is not inherited.** The new task starts unassigned.
- **`dependencies` may name other tasks of the goal, by identifier,** but not the goal itself or a task that waits for the goal. Array indices work only inside a goal create, so when you add several tasks that depend on each other, send them in dependency order and use the identifier each response returns.
- **The goal follows its leftmost task.** The new task lands in the board's default column unless you send `column_id`, so a goal in Doing goes back to Backlog when its new task starts there.

**A `parent_goal` that cannot be used returns `422` under `errors.parent_goal`, and nothing is created.** Read the message, correct the request and send it again. Do not drop the field to make the request pass, because that creates the task outside the goal:

| The value | What to do |
|---|---|
| Is not a string, or is blank | Send the identifier as a string |
| Matches no goal on this board, a goal on another board included | Check the identifier and that the token is for the right board |
| Names a `work` or `defect` task | Send the goal's identifier, not a task's |
| Names a goal that is archived, Done, or waiting for its `after_goal` result | Tell the user the goal is closed, and let them choose another open goal or a standalone task |
| Comes with the Done column's `column_id` | Send an earlier column, or leave `column_id` out |
| Names a goal the task's `dependencies` wait for | Remove that dependency |
| Comes with `type: "goal"` or nested `tasks` | Leave it out |

**Check `parent_id` in the `201` response.** It holds the goal's database id. A `null` means the server is older than `parent_goal` and ignored it, so the task exists outside the goal. Tell the user, who can move it in the board UI, and do not create it again.

## Consuming Provided Context

When this skill is reached through the orchestrator with a provided context bundle (a **read-only markdown context bundle** — the enumerated `--dir` / directory-path files — plus the user's creation intent), mine that context to populate task fields instead of forcing blind codebase exploration — but **context informs, it never replaces.**

Map the context to fields:

| In the markdown context | Populates |
|---|---|
| File references, paths, modules touched | `key_files` |
| Stated conventions, "follow X", existing-pattern references | `patterns_to_follow` |
| Requirements, goals, definitions of done | `acceptance_criteria` and `description` |
| Risks, "don't do X", known traps, prior failures | `pitfalls` |

**Rules:**

- **Context augments the user's interactive intent — it never silently overrides it.** When the bundle and the user's stated intent disagree, surface the conflict and confirm with the user; do not quietly prefer the document.
- **Context is a source, not a substitute for the contract.** The Required Fields Checklist and the five review_queue-scored fields (`acceptance_criteria`, `testing_strategy`, `security_considerations`, `pitfalls`, `patterns_to_follow`) are **still required** on every task. Context that doesn't cover a required field does not excuse leaving it blank — fill it from the user, the codebase, or sensible defaults.
- **The bundle is read-only.** Consume it as reference material; never edit the source markdown.
- The orchestrator gate still applies: this skill runs only when reached through `stride-workflow` (see the **STOP — orchestrator check** at the top of this file). A populated context bundle does not change that.

Context-informed creation is faster and better-grounded than blind exploration — but a rich context bundle is a head start on the specification, not a replacement for it.

## Red Flags - STOP

- "I'll just create a simple task"
- "The agent can figure out the details"
- "This is self-explanatory"
- "I'll add details later if needed"
- "Just need title and description"
- "I'll skip acceptance_criteria — it's obvious from the title"
- "testing_strategy doesn't really apply to this one"
- "security_considerations is someone else's problem — I'll leave it empty"
- "pitfalls is just nice-to-have, I'll come back to it"
- "patterns_to_follow can stay empty — the agent has the codebase"

**All of these mean: Add comprehensive details NOW.** The last five also mean: **an empty pill on the review_queue dashboard.**

## Rationalization Table

| Excuse | Reality | Consequence |
|--------|---------|-------------|
| "Simple task, no details needed" | Agent spends 3+ hours exploring | 3+ hours wasted on discovery |
| "Self-explanatory from title" | Missing context causes wrong approach | Wrong solution, must redo |
| "Agent will ask questions" | Breaks flow, causes delays | Back-and-forth wastes 2+ hours |
| "Add details later" | Never happens | Minimal task sits incomplete |
| "Time pressure, need quick" | Rich task saves MORE time | Spending 5 min now saves 3 hours later |
| "acceptance_criteria is obvious from the title" | Reviewers can't grade against a definition that doesn't exist | Empty pill on review_queue + ambiguous "done" |
| "testing_strategy doesn't apply here" | Even doc tasks have verification (render, link-check, grep) | Empty pill on review_queue + no test gate |
| "security_considerations doesn't apply here" | Almost every change touches input, authz, or data exposure; "none — pure styling change" is itself a valid considered answer | Empty pill on review_queue + unreviewed security risk |
| "pitfalls is just nice-to-have" | Pitfalls is the cheapest way to prevent the wrong fix | Empty pill on review_queue + repeat mistakes |
| "patterns_to_follow can stay empty" | Without referenced patterns, the agent invents inconsistent ones | Empty pill on review_queue + style drift |

## Common Mistakes

### Mistake 1: String arrays instead of object arrays
```json
WRONG: "verification_steps": ["mix test", "mix credo"]
RIGHT: "verification_steps": [
  {"step_type": "command", "step_text": "mix test", "position": 0}
]
```

### Mistake 2: Wrong type value
```json
WRONG: "type": "task"
WRONG: "type": "bug"
RIGHT: "type": "work"
RIGHT: "type": "defect"
```

### Mistake 3: Missing key_files
```json
WRONG: No key_files specified
RIGHT: "key_files": [
  {"file_path": "path/to/file.ex", "note": "Why modifying", "position": 0}
]
```

Result: Another agent claims overlapping task, causing merge conflicts.

### Mistake 4: Vague acceptance criteria
```json
WRONG: "acceptance_criteria": "Works correctly"
RIGHT: "acceptance_criteria": "Toggle visible in settings\nDark mode applies site-wide\nPreference persists"
```

## Implementation Workflow

1. **Gather context** - Understand the full requirement
2. **Check dependencies** - Are there existing tasks this depends on?
3. **Identify files** - Which files will change?
4. **Define acceptance** - What does "done" look like?
5. **Specify tests** - How will this be verified?
6. **Document pitfalls** - What should be avoided?
7. **Create task** - Use checklist above
8. **Call API** - `POST /api/tasks` with the complete JSON under the `task` root key, plus a top-level `agent_name` beside it

## Real-World Impact

**Before this skill (5 random tasks):**
- Average time to completion: 4.7 hours
- Questions asked: 12 per task
- Rework required: 60% of tasks

**After this skill (5 random tasks):**
- Average time to completion: 1.3 hours
- Questions asked: 1.2 per task
- Rework required: 5% of tasks

**Time savings: 3.4 hours per task (72% reduction)**

## Field Quick Reference

Use these exact values — any other value will be rejected.

| Field | Type | Valid Values | Required |
|-------|------|-------------|----------|
| `type` | enum | `"work"`, `"defect"`, `"goal"` | Yes |
| `priority` | enum | `"low"`, `"medium"`, `"high"`, `"critical"` | Yes |
| `complexity` | enum | `"small"`, `"medium"`, `"large"` | No |
| `needs_review` | boolean | `true`, `false` | No (default: false) |
| `created_by_agent` | string | The plugin's agent name (same as `agent_name` on claim/complete) | No (create-only; forbidden on `PATCH`) |
| `agent_name` | string | The plugin's agent name (same as `agent_name` on claim/complete) | Yes — **top-level**, beside the `task` root key (not a task field) |
| `acceptance_criteria` | string | Newline-separated text | No |
| `patterns_to_follow` | string | Newline-separated text | No |
| `dependencies` | array | Task identifiers `["W45", "W46"]` | No |
| `parent_goal` | string | Identifier of an open goal on this board, e.g. `"G12"` | No (create-only; `work` and `defect` only; see [Adding a Task to an Existing Goal](#adding-a-task-to-an-existing-goal-parent_goal)) |
| `pitfalls` | array | Strings `["Don't do X", "Avoid Y"]` | No |
| `technical_details` | object | Free-form JSON object of any additional technical info | No |
| `behaviour_test_matrix` | array | Row objects: `category` (one of the 7 fixed categories), `behaviour`, `test_name`, `type` (`"unit"`/`"integration"`/`"manual"` or a `/`-joined combo), `status` (`"planned"`/`"passing"`/`"failing"`/`"not_applicable"`), `na_reason`, `position` | No at the API, but written by default (see below); if non-empty, all 7 categories must appear |

## Embedded Object Formats — WRONG vs RIGHT

### verification_steps

```json
WRONG (strings — will be rejected):
"verification_steps": ["mix test", "mix credo --strict"]

WRONG (missing required fields):
"verification_steps": [{"step_text": "mix test"}]

RIGHT (objects with all required fields):
"verification_steps": [
  {
    "step_type": "command",
    "step_text": "mix test",
    "expected_result": "All tests pass",
    "position": 0
  }
]
```

**Required fields:** `step_type` (`"command"` or `"manual"` only), `step_text`, `position` (integer >= 0)
**Optional fields:** `expected_result`

### key_files

```json
WRONG (strings):
"key_files": ["lib/my_app/tasks.ex"]

WRONG (absolute path):
"key_files": [{"file_path": "/lib/my_app/tasks.ex", "position": 0}]

RIGHT:
"key_files": [
  {
    "file_path": "lib/my_app/tasks.ex",
    "note": "Add query function",
    "position": 0
  }
]
```

**Required fields:** `file_path` (relative, no leading `/` or `..`), `position` (integer >= 0)
**Optional fields:** `note`

### testing_strategy

```json
WRONG (string values for test arrays):
"testing_strategy": {
  "unit_tests": "Test login with valid credentials"
}

RIGHT (arrays of strings):
"testing_strategy": {
  "unit_tests": ["Test valid login", "Test invalid login", "Test an empty password is refused", "Test SQL in the email field is treated as text"],
  "integration_tests": ["Full auth flow"],
  "edge_cases": ["Empty password", "SQL injection"],
  "coverage_target": "100% for auth module"
}
```

**Valid keys:** `unit_tests`, `integration_tests`, `manual_tests`, `edge_cases`, `coverage_target`
**All values** must be strings or arrays of strings.

**Charter-ready manual tests (the default).** Write each `manual_tests` entry as a risk charter: a **target** plus the **information to discover** ("Explore <target> to discover <information>"), not a click script of steps, tools, browsers or modes. When the **stride-codex-exploratory-testing plugin is available** in the session, each entry is run as an exploratory **charter** (see `stride-workflow` Step 6.5), and a script such as "open the devtools Network tab" or "check it in light and dark mode" becomes a visual charter that is handed back rather than explored. This is authoring guidance only: the `testing_strategy` shape, the API's validation and the review_queue empty-pill gate are unchanged, `manual_tests` entries are not longer-required, and terse entries still validate. A task with no manual tests needs none; a docs-only or backend-only task charters its own target (a document, a function, an endpoint).

**Lens-driven edge cases (UI or HTTP features).** For a UI or HTTP feature, write `edge_cases` after considering each change-risk lens whose *When it applies* trigger matches the change, and name the lens in the entry: **Change the Rights** (rights changed mid-session), **Shadow Decision** (client and server deciding the same thing), **Who Else Is Watching** (which views refresh), **Pull the Rug** (the parent deleted underneath), **Every Surface** (every surface that renders the entity), **Every Locale** (every shipped locale) and **Developer Guidebook** (docs drift), plus, for web/HTTP targets only, **Other Verbs** (other HTTP verbs) and **After the Headers** (failure after the headers are sent). Skip a lens whose trigger does not match; a backend-only or docs-only task keeps its ordinary edge cases, though Developer Guidebook may still match its docs drift. The lenses live in the stride-codex-exploratory-testing plugin's `heuristics` skill (`stride-codex-exploratory-testing/skills/heuristics/SKILL.md`), which is their only catalog: name them, never copy their text. The rights and failure lenses mean testing your own system under authorization, on test data you created, and none of this changes who may authorize an exploratory target.

**One unit test per edge case, and no session.** An edge case is a boundary whose right answer is already known, so a unit test settles it; exploring is for questions nobody can answer yet. Pair every `edge_cases` entry, one named after a lens included, with a `unit_tests` entry that names the test asserting it; no entry is ever run as a charter; by unit test we mean an automated test of just that boundary. When you cannot say what the right result is, you do not have an edge case: write a `manual_tests` charter instead. Never word a manual test so that it asks an edge case over again. A boundary an in-process test cannot see still gets a unit test, which may start a real local server. A `behaviour_test_matrix` row about an edge case names that unit test. The `testing_strategy` shape and its validation stay as they are.

- Before: `"Open the devtools Network tab and test in light and dark mode"`
- After: `"Explore the theme toggle across pages and sessions to discover where the saved preference is ignored or goes stale"`
- Edge case after a matching lens: `"Who Else Is Watching: a second open tab shows the new theme after the toggle"`

### behaviour_test_matrix

**Write it by default.** When a task's `testing_strategy` names any unit or integration test, give the task a `behaviour_test_matrix` with a row for each of the seven categories. A category the change does not touch is not a reason to leave the field out: waive that row with `status: "not_applicable"` and a one-line `na_reason`, and keep the other rows.

**A strategy with only `manual_tests`** gets a matrix when those checks exercise behaviour the change introduces or modifies. Each row then takes one of those entries as its `test_name`, and its `type` is `"manual"`. A `Boundary` or `Null / empty` row is the exception, because it describes an edge case: name a unit test there and add it to `unit_tests`. Waive the row only when the change cannot meet that condition. When the manual checks only proof-read docs, copy or config, leave the matrix out and say so.

**Leave it out only when the task has no testable behaviour** — a change to docs, copy or configuration alone — and give the reason in one sentence of the `description`, such as `No behaviour_test_matrix: the change edits documentation only.` An omission with no reason looks like a mistake.

**Each row's `test_name` is a test `testing_strategy` lists.** A waived row names none and carries `na_reason`. When a row calls for a test that is missing from the strategy, add it to `testing_strategy` first; the matrix maps those tests to behaviours and never stands in for `testing_strategy`, which is still one of the five scored fields.

**The server has not changed.** An absent, `null` or empty matrix is still accepted and is never an empty pill, since no review_queue score reads the matrix, and a non-empty matrix missing a category is still rejected. Writing it by default is how tasks are authored here, not something the API enforces.

The rules below cover the shape of what you write.

```json
WRONG (strings — must be row objects):
"behaviour_test_matrix": ["Happy path: toggle persists", "Boundary: bad value falls back"]

WRONG (invented category — the 7 categories are fixed):
"behaviour_test_matrix": [{"category": "Performance", "behaviour": "…", "test_name": "…", "status": "planned", "position": 0}]

WRONG (non-empty but missing categories — a partial matrix is rejected):
"behaviour_test_matrix": [
  {"category": "Happy path", "behaviour": "…", "test_name": "…", "status": "planned", "position": 0}
]

WRONG (waived row with neither a real test_name nor an na_reason):
"behaviour_test_matrix": [{"category": "Concurrency", "behaviour": "…", "test_name": "N/A", "status": "not_applicable", "position": 4}]

RIGHT (row shape — excerpt; a valid matrix carries all 7 categories, see the Complete Task Object above):
"behaviour_test_matrix": [
  {
    "category": "Happy path",
    "behaviour": "Toggling dark mode persists the preference and applies the theme site-wide",
    "test_name": "test/kanban_web/live/user_live/settings_test.exs — \"persists the selected theme\"",
    "type": "unit",
    "status": "planned",
    "position": 0
  },
  {
    "category": "Concurrency",
    "behaviour": "N/A — the theme is a single-user preference write with no concurrent-writer path",
    "test_name": "N/A",
    "status": "not_applicable",
    "na_reason": "Only the owning user writes their own theme preference; there is no shared-state race to cover",
    "position": 4
  },
  {
    "category": "Lifecycle / wiring",
    "behaviour": "The stored theme is applied before first paint on a full page load",
    "test_name": "test/kanban_web/live/user_live/settings_test.exs — \"applies the stored theme on mount\"",
    "type": "integration / manual",
    "status": "planned",
    "position": 5
  }
]
```

The excerpt above shows 3 rows to keep the shape readable. A real matrix also carries rows for `Boundary`, `Error / exception`, `Null / empty`, and `Contract / serialization` — copy the Complete Task Object example instead, which has all seven.

**Required fields (per row):** `category`, `behaviour`, `status` (defaults to `"planned"` when omitted)
**Always supply:** `position` (integer >= 0). Unlike `key_files` and `verification_steps`, the API does **not** reject a row missing `position` — but it is how a row records its intended order, so treat it as required in practice. Emit the rows in that order as well: nothing re-sorts the array for you, so a matrix whose `position` values disagree with its array order is stored and rendered in array order.
**Conditionally required:** `test_name` — required **unless** the row is waived; a waived row must supply `na_reason` instead (one line saying why the behaviour needs no test). A row is waived when `status` is `"not_applicable"` **or** `test_name` reads as N/A (`"N/A"`, `"na"`, `"not applicable"`, `"not_applicable"`, case-insensitive). A row with neither a real `test_name` nor an `na_reason` is rejected.
**Optional fields:** `type`, `na_reason`

**The 7 fixed categories** (exact strings, canonical order — any other value is rejected):

`"Happy path"`, `"Boundary"`, `"Error / exception"`, `"Null / empty"`, `"Concurrency"`, `"Lifecycle / wiring"`, `"Contract / serialization"`

**`type` tokens:** `"unit"`, `"integration"`, `"manual"` — or a `/`-joined combination with optional surrounding whitespace, e.g. `"unit / manual"` or `"unit/integration/manual"`. Every token in the combination must be one of the three.

**`status` enum:** `"planned"`, `"passing"`, `"failing"`, `"not_applicable"` (default `"planned"`). Rows you author at **creation** time are `"planned"` — the implementing agent advances a row as the named test is written and run.

**Shape:** an array of row objects, each pairing one behaviour the change must satisfy with the real test that covers it. Name a **real test** — the test file, or `path/to/test.exs — "test name"` for a test you plan to add. Prefer a test *name* over a bare `file:line`: at creation time the test does not exist yet, so a line number is invented and goes stale the moment anything is inserted above it. Otherwise explicitly waive the row with `na_reason` — never leave a row with neither. The field is optional at the API (absent, `null`, and `[]` all pass), but a **non-empty** matrix must include at least one row for **every** one of the 7 categories; a partial matrix is rejected with `must include at least one row for every category. Missing: <names>`. A malformed top-level value is rejected with `must be an array of objects with category, behaviour, test_name, type, status, and position fields`. Row text is stored and later rendered, so never record secrets or credentials in `behaviour`, `test_name`, or `na_reason` — nothing on the server strips them, so this rule is the only thing protecting them. Raw HTML is a separate matter with a real control behind it: every render path interpolates row text through auto-escaped HEEx and never a raw-HTML helper, and the API rejects an out-of-vocabulary `category` or `status` outright, so markup in a row renders as literal text rather than executing. Keep row text free of raw HTML anyway, as hygiene.

### security_considerations

```json
WRONG (single string):
"security_considerations": "Sanitize user input"

WRONG (object):
"security_considerations": {"input": "Sanitize user input"}

RIGHT (array of strings):
"security_considerations": [
  "Validate and sanitize the uploaded filename to prevent path traversal",
  "Authorize the requesting user owns the board before mutating",
  "Parameterize the query — never interpolate the search term into raw SQL"
]
```

**Shape:** array of strings, each naming a specific security implication the implementing agent must address (input validation, authorization boundaries, secret handling, injection surfaces, data exposure). If the change genuinely has no security surface, state that explicitly (e.g. `["None — pure CSS/styling change, no input or authz touched"]`) rather than leaving it empty.

### technical_details

```json
❌ WRONG (string — should be an object):
"technical_details": "Uses ULIDs and retries 3x"

✅ RIGHT (free-form object — any keys you like):
"technical_details": {
  "data_shapes": {"event": {"id": "uuid", "type": "string"}},
  "gotchas": ["The webhook retries 3x with backoff", "IDs are ULIDs, not integers"],
  "external_refs": ["https://example.com/api-docs"]
}
```

**Shape:** a free-form JSON object holding any additional technical information that doesn't fit the structured fields — data shapes, gotchas, external references, sequencing notes, anything that helps the implementing agent. **Unlike `testing_strategy`, it has NO fixed `valid_keys`** — use whatever keys best describe the task. It is optional (omit it when there is nothing extra to capture) and is **not** one of the five review_queue-scored fields.

---
**References:** For the full field reference, see `api_schema` in the onboarding response (`GET /api/agent/onboarding`). For endpoint details, see the [API Reference](https://raw.githubusercontent.com/cheezy/kanban/refs/heads/main/docs/api/README.md).
