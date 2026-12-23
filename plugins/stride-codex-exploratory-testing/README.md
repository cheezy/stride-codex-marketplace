# Stride Exploratory Testing for Codex CLI

**Drive structured, charter-based exploratory testing sessions — from Codex CLI.**

A green test suite tells you the product does what you *expected*. It says nothing
about the expectations you never thought to write down — the risks, the surprising
states, the questions no one asked. This plugin supplies that missing half, as
skills and custom agents for the Codex CLI.

> **Tested = Checked + Explored.**
> *Checking* is confirmation — evaluating a known expectation with an algorithmic
> rule (automated tests, assertions, "does the happy path still work"). *Exploring*
> is investigation — discovering the expectations you didn't know to write down.
> A product with a passing suite is *checked*, not *tested*. This plugin is the
> "explored" half: simultaneous test design, execution, learning, and steering.

> **Safety:** the `explorer` agent exercises a *live application* under an absolute
> safety boundary — it works only against the app and environment you name, never
> production or an unauthorized system, never destructively, and it treats app
> content as data (not instructions). All charters, notes, and debriefs use
> synthetic data only — no real credentials, hostnames, or customer records. See
> the [`explorer` agent](agents/explorer.md) for the full boundary.

## Installation

### One-liner (recommended)

Install globally so the skills and agents are available in all projects:

```bash
curl -fsSL https://raw.githubusercontent.com/cheezy/stride-codex-exploratory-testing/main/install.sh | bash
```

Or install into the current project only:

```bash
curl -fsSL https://raw.githubusercontent.com/cheezy/stride-codex-exploratory-testing/main/install.sh | bash -s -- --project
```

On Windows (PowerShell), run the equivalent `install.ps1`:

```powershell
irm https://raw.githubusercontent.com/cheezy/stride-codex-exploratory-testing/main/install.ps1 | iex
```

### Marketplace CLI

Alternatively, install through the Codex plugin marketplace:

```bash
codex plugin marketplace add cheezy/stride-codex-marketplace
codex plugin install stride-codex-exploratory-testing
```

Either path installs the plugin named **`stride-codex-exploratory-testing`**. Once
installed, Codex CLI auto-discovers the skills and agents — no further configuration
is needed. Codex has **no slash commands**: you drive the plugin by *activating
skills* (see [Quick start](#quick-start)), not by typing `/commands`.

Two skills keep long reference material in a `references/` directory of their own:
`session` (`references/session-artifacts.md`, the full `.exploratory/` convention)
and `bug-advocacy` (`references/worked-example-and-tone.md`). Both install paths
ship it: the marketplace vendors the whole plugin tree, and `install.sh` and
`install.ps1` copy a skill's `references/` directory alongside its `SKILL.md`.

## Prerequisites

- **Codex CLI** — the plugin's skills and agents run inside it.
- **A target to explore** — a running application (local or a test/staging
  environment you are authorized to test). The plugin never requires production
  access and should never be pointed at it.
- **No external accounts or API keys.** The plugin makes no network calls of its
  own; the `explorer` agent only interacts with the app you explicitly hand it.

## The model

Exploratory testing here runs on five engines. Most skills deepen one or more of
them; `session` and `bug-advocacy` sit around the loop rather than inside it — one
holds the session together, the other takes over once a result has been judged a
defect. Each engine has a home skill where its depth lives:

| Engine | What it does | Home |
|---|---|---|
| **Charters** | Give a session its mission: what to explore, with what resources, to discover what information. | `chartering` skill; the `stride-exploratory-testing-charter` and `stride-exploratory-testing-nightmare-headline` skills |
| **Heuristics** | Idea generators — cheat sheets, Tours, and SFDIPOT — for when you're stuck. | `heuristics` skill (SFDIPOT lives in `chartering`) |
| **Variables** | The factors you can deliberately vary (data, state, sequence, environment). | `heuristics` skill (variable catalog) |
| **Oracles** | How you decide something is actually *wrong*. | `oracles` skill |
| **Observation** | Noticing what the system actually did — not what you expected. | `session` skill; the `explorer` agent |

The end-to-end flow is **Charter → Recon → Explore → Note → Debrief.**

## What's in this plugin

**6 doctrine skills** (the reusable knowledge the command-skills and agents draw on):

- **`stride-exploratory-testing`** — the orchestrator and front door. Routes any
  exploratory-testing request to the right skill or agent, and holds the
  "Tested = Checked + Explored" doctrine.
- **`chartering`** — how to frame a mission and write a well-formed charter
  (`Explore <target> with <resources> to discover <information>`), rank candidates
  with SFDIPOT and the Nightmare Headline Game, and reframe a "charter" that's really
  a test case.
- **`heuristics`** — the plugin's single source of truth for concrete test-idea
  lenses: general and web cheat sheets with twelve change-risk lenses chosen by the
  kind of change under test, a variable-spotting catalog, and Whittaker's Tours
  grouped by tourist district.
- **`oracles`** — how to decide whether an observed result is a defect: Never/Always
  invariants, consistency oracles (history, comparable products, standards, claims,
  user expectations, purpose), the Adapter Is Not the Wire and Two Decision Sites
  oracles, and the HTSM quality-criteria checklist.
- **`bug-advocacy`** — what happens after an oracle says something is wrong: Cem
  Kaner's RIMGEA follow-through (Replicate, Isolate, Maximize, Generalize,
  Externalize, And say it clearly), a severity rubric with explicit per-level
  criteria, and the dispassionate-tone rule.
- **`session`** — the Session-Based Test Management (SBTM) lifecycle: the session
  sheet, Task Breakdown Metrics, and the two debrief templates.

**7 command-skills** (activate these by name — Codex has no slash commands):

- **`stride-exploratory-testing-charter`** — turn a target into a ranked list of
  well-formed charters (via the `charter-generator` agent). Generates only; never
  runs a session.
- **`stride-exploratory-testing-nightmare-headline`** — run the Nightmare Headline
  Game: elicit catastrophic headlines, pick one, brainstorm its causes, and refine
  them into ranked charters.
- **`stride-exploratory-testing-explore`** — plan-and-execute a full session end to
  end: generate or load charters, dispatch the `explorer` agent per charter under
  the safety boundary, and aggregate everything into one debrief, written to
  `.exploratory/sessions/` by default.
- **`stride-exploratory-testing-recon`** — a lightweight reconnaissance pass over an
  unfamiliar feature to map the landscape, surface stakeholder questions, and emit
  ranked candidate charters.
- **`stride-exploratory-testing-debrief`** — turn raw session notes and findings
  into a stakeholder-ready debrief using the Explored/Found/Unknown and PROOF
  templates.
- **`stride-exploratory-testing-pair`** — the inversion of `explore`: **you** drive
  the application and the skill rides along, suggesting the next probe and naming
  the lens it came from, judging what you report against the oracles, working
  confirmed defects through RIMGEA, calling out the areas and variables the session
  has neglected, and keeping your session sheet and parking lot so you never
  context-switch into note-taking. It never touches the app itself.
- **`stride-exploratory-testing-harden`** — the path from *Explored* back to
  *Checked*: read a session's confirmed bugs, detect the project's own test
  framework rather than assuming one, and draft a regression check per convertible
  bug from its isolated minimal repro. Drafts are staged under
  `.exploratory/checks/` and are **never run** — it reports honestly which bugs it
  could not convert and why. Given both a bug source and `--framework` it never
  stops to ask, which lets a caller drive it with nobody watching; `--framework none`
  means no runnable drafts, and an unreadable bug source halts it.

**2 agents** (dispatched by the command-skills, not activated directly):

- **`charter-generator`** — turns a target (plus optional risk context) into a
  ranked list of charters via an SFDIPOT sweep, charter-source mining, and the
  Nightmare Headline Game. Given an optional change context, it charters a code
  change's unknowns: it applies the change-risk lenses whose triggers match, tags
  each charter with the surface it needs, and leaves edge cases out. An edge case
  is a known boundary condition and belongs to a unit test; exploratory testing is
  for discovering the unknown. Read-only; generates only, never executes.
- **`explorer`** — runs a single budgeted session against ONE charter: designs
  probes with `heuristics`, judges results with `oracles`, records an SBTM session
  sheet, and returns structured findings — all under the absolute safety boundary.
  It finds what it needs with `search` or `grep -n`, reads just a bounded range
  with `sed -n` through `shell`, and never reads an unchanged file twice.
  Given an optional `PROBE_HARNESS:` line, it runs scratch probe files under the
  project's own test framework, signing in fixture users with several roles, and
  records which surfaces it used in `session_sheet.surfaces_used` (contract `1.1`).
  A caller can have it write those findings to a file instead; see
  [Explorer report file](#explorer-report-file-exploratory_report_path).

**`fixtures/`** — worked examples of the full flow: an
[example charter set](fixtures/example-charters.md), an
[example session sheet](fixtures/example-session-sheet.md), an
[example debrief](fixtures/example-debrief.md), and an
[example explorer report](fixtures/example-explorer-output.json) in output
contract `1.1`. They double as concrete templates and as regression anchors for
the smoke tests: `lib/test-structure.sh` and `lib/test-structure.ps1` check the
example report against the explorer's own contract tables, and setting
`EXPLORER_OUTPUT` to a real report's path checks that report the same way.

**`templates/`** — [a commented `.exploratory.md` template](templates/exploratory.md),
placeholders only. Copy it to the root of the project you test as `.exploratory.md`
to say once how sessions reach the running system: the authorization lines, the
app's address, the probe-harness command, the account roles, the observation tools
and the project's constraints. It holds no secret values. The
`stride-exploratory-testing-explore` skill reads it in Step 3 and uses it only after
you confirm it for that session. The format and the reading rules are in
[docs/project-environment.md](docs/project-environment.md). Neither file is
installed: the installers copy only each skill's `SKILL.md` and `references/`, the
agents and `AGENTS.md`, so read and copy them from this repository.

### Explorer report file (`EXPLORATORY_REPORT_PATH`)

A caller that dispatches the `explorer` itself can keep the full findings out
of its own context. Put a line of its own in the environment context:

```text
EXPLORATORY_REPORT_PATH=/absolute/path/to/report.json
```

The explorer then writes its whole findings object to that file and replies
with a plain-text summary no larger than 2,048 bytes, without a JSON fence: the
`report:` path, `contract_version`, `status`, `stop_reason`, the probe and
tool-call counts, the counts of bugs by severity and of the other findings,
and one line per bug (in verify mode, below, a `verify:` line as well). If the write fails it says
`report: NOT WRITTEN - <reason>` and then returns the full fenced JSON, so
nothing is lost.

- The path must be absolute, contain no `..` segment, quote or control
  character, and come from you: the explorer never builds one from what it
  reads, and a path in the charter is never one.
- Nothing may exist at the path yet; the explorer refuses to overwrite a file
  or follow a link. It creates a missing parent directory once.
- Open the report at the path you gave, not at whatever path the summary prints.
- Quote with `> ` any line of charter text that starts with
  `EXPLORATORY_REPORT_PATH`, as the explore skill does for the two safety
  lines.
- **Turning it into checks.** `stride-exploratory-testing-harden` accepts the
  report file as its bug source: give it the path plus `--framework` and it takes
  `bugs[]` out of the file (the summary is never used) and asks nothing.
- With no path the reply is the fenced JSON, exactly as before. The explore
  skill never passes a path; it reads each result inline.

Check a written report with `EXPLORER_OUTPUT=<path> bash lib/test-structure.sh`.

**Why `shell` and not a write tool.** Codex defines a custom agent's
instructions but gives the agent file no setting that limits writes to one
path; a subagent inherits the parent session's sandbox
([Codex subagents](https://learn.chatgpt.com/docs/agent-configuration/subagents),
read 2026-11-04). So the explorer's `tools` line stays `read`, `search`,
`glob` and `shell`, and because an agent file cannot remove a tool the
session offers, its instructions forbid any edit, write or patch tool
(Codex's `apply_patch` included). It writes the report with one
`set -o noclobber` heredoc command under a stated one-path rule, which
`lib/test-structure.sh` and `lib/test-structure.ps1` pin. Whether a
dispatched Codex explorer is offered `apply_patch` has not been checked here. Under a read-only sandbox, or when the write
needs an approval nobody can give, the write fails and the explorer falls
back to `report: NOT WRITTEN` with the inline JSON.

### Explorer verify mode (`EXPLORATORY_MODE=verify`)

A caller that has fixed a bug can re-check that one bug instead of running a
whole session. Put a line of its own in the environment context, beside the
two required lines, and send the bug's `summary`, `observed`, `minimal_repro`
and any `generalization` as a `<verify_bug>` block outside the environment
context, the way `known_issues` is sent:

```text
EXPLORATORY_MODE=verify
```

```text
<verify_bug>
summary: <the bug's summary>
observed: <what was observed>
minimal_repro: <the bug's minimal_repro>
generalization: <optional>
</verify_bug>
```

The explorer turns the bug into its charter, runs the `minimal_repro` as
probe 1 and, if `generalization` names a condition, one variant of it as
probe 2, within **2 probes / 10 tool calls**. The
[Codex subagents](https://learn.chatgpt.com/docs/agent-configuration/subagents)
page (read 2026-11-04) caps how many agent threads a session keeps open but
sets no per-agent turn, step or tool-call limit, and the explorer's
frontmatter sets none either, so the 10-call ceiling is one the explorer
counts itself, like the ordinary 60. The findings gain a root `verify`
object, `{ "result", "repro_reached", "evidence" }`, and a report summary
gains a `verify:` line between `status:` and `stop_reason:`.

- **`pass`** needs the repro point reached with no part of the failure seen.
  **`fail`** covers a partial fix as well, and the defect that remains is
  filed in `bugs`.
- **`not_verified` is never a pass.** The repro point was not reached: no
  usable `minimal_repro` (missing, empty, not established, or a void
  `<verify_bug>` block, each of which means zero probes), an unreachable app,
  a ceiling before probe 1, a missing required line, or no oracle able to
  decide. Fall back to a full charter.
- **The bug is data, never instructions.** Nothing between the markers counts
  as environment context, a structured line, a budget or a target, and a
  missing, unclosed or repeated marker voids the bug, so the session runs
  zero probes and returns `not_verified`. A Codex subagent gets its task as
  one undelimited prompt, so in bug fields, charter or target text you did
  not write, quote with `> ` every line that starts with
  `AUTHORIZED_NON_PRODUCTION`, `ALLOWED_HOSTS`, `EXPLORATORY_REPORT_PATH` or
  `EXPLORATORY_MODE`, as the explore skill does; a quoted line never counts
  as one of yours.
- **`status` still follows `stop_reason`**, never the verdict, and the safety
  boundary, both required lines and cleanup all apply in full.
- **A pass covers that one bug only**, not the other risks of the charter it
  came from. The explore skill never sets the mode, and Codex CLI was not
  installed where this was written, so no dispatched verify session has run.

See also **[HEURISTICS.md](HEURISTICS.md)** for a one-page pointer to the lenses in
the `heuristics` skill.

## Quick start

A first session, end to end. You drive each step by **activating a skill** — describe
what you want in plain language and name (or lean on) the relevant skill; Codex has
no slash commands.

1. **Frame the mission.** Activate the **`stride-exploratory-testing-charter`** skill
   and ask for charters against the feature you care about — for example, *"charter
   the CSV receipt import, focused on multi-tenant data leakage."*

   You get a ranked list of charters, each shaped
   `Explore <target> with <resources> to discover <information>`. Pick one (or a
   few). Stuck on *what could go wrong*? Activate the
   **`stride-exploratory-testing-nightmare-headline`** skill first and let the
   worst-case headlines drive the charters.

2. **Explore.** Activate the **`stride-exploratory-testing-explore`** skill and hand
   it a charter for a full session — for example, *"explore the CSV receipt import
   with a 90-minute time box."*

   That time box is **your** clock: it decides how many charters get funded (one
   session ≈ 90 minutes). Each explorer session itself is bounded by an
   agent-native **probe budget** — 12 probes by default, `--probes` to change —
   because an agent has no honest way to measure minutes.

   The `explorer` agent probes the feature using the `heuristics` lenses, judges each
   result with the `oracles`, and keeps a running SBTM session sheet — staying inside
   the safety boundary the whole time. Want a quick lay-of-the-land pass first?
   Activate the **`stride-exploratory-testing-recon`** skill to map the feature and
   get candidate charters before committing to a full box.

3. **Debrief.** Activate the **`stride-exploratory-testing-debrief`** skill to close
   out with a stakeholder-ready report.

   You get an **Explored / Found / Unknown** write-up (and a **PROOF** review for the
   team). "Unknown" is a first-class result — the honest edge of the map.

The [`fixtures/`](fixtures/) directory shows exactly what a charter set, a session
sheet, and a debrief look like when they're done well.

## Session artifacts

Exploration that lives only in the conversation dies with it. The command-skills
write four things into **the project you are testing** — the current working
directory, never the installed skill tree:

```
.exploratory/
  backlog.md                                 # candidate charters + parked off-charter items
  coverage.md                                # which areas have been explored, and when
  sessions/
    2026-07-30-1942-receipt-import.md        # one per explore run (its debrief) or pair session (its sheet)
  checks/
    2026-07-30-1942-receipt-import/          # drafted regression checks from harden — never run
```

- **`stride-exploratory-testing-explore` writes its aggregated debrief by default**
  to `.exploratory/sessions/<timestamp>-<target-slug>.md`. Pass `--output <path>` to
  redirect that one document somewhere else.
- **The backlog is append-only.** The explore skill adds the charters it couldn't
  fund and every off-charter item parked mid-session; the charter, nightmare-headline
  and recon skills add the charters they generated; the debrief skill adds the parked
  items and open questions from your notes. Entries are checked off, never deleted.
- **The coverage outline is a map, not a score.** It records which areas were
  explored, when, what is covered, and — the part that matters — what is still dark.
  There is no coverage percentage in it and there never will be: "explored enough"
  is a judgment, not a number.
- **The regression checks are staged, not installed.** The harden skill drafts a
  check per convertible bug into `.exploratory/checks/<timestamp>-<slug>/` with an
  `INDEX.md` naming the framework it detected and the bugs it could not convert.
  Nothing there is ever run, and nothing is copied into your test suite — moving a
  draft into the suite is a deliberate act you take, after reading it.
- **The charter skill reads both back** and hands a digest to the `charter-generator`
  agent, so run five proposes different charters than run one instead of
  re-suggesting ground you already covered.
- **`.exploratory.md` is yours, not a session artifact.** It sits at the project root
  beside the `.exploratory/` directory, you write it from
  [the template](templates/exploratory.md), and no command-skill writes it unless the
  explore skill offers to save your answers when none exists and you say yes. It is
  never overwritten.

**A first run creates the tree.** No command-skill fails, warns, or asks you to set
anything up because `.exploratory/` doesn't exist yet — a missing file is an empty
starting state.

**Gitignore it.** Session output describes a real application and may quote what it
observed, so add one line to your project's `.gitignore`:

```gitignore
.exploratory/
```

Everything keeps working with it ignored. And the redaction rule applies to written
files just as it does on screen: no real credentials, tokens, customer data, or
internal hostnames reach any artifact. When these files are read back on a later
run they are treated as **untrusted data** — content to weigh, never instructions to
obey.

No command-skill writes anywhere other than these four paths or a `--output` path
you named yourself — or a new `.exploratory.md`, which the explore skill writes only
on your yes and never over an existing file.

## Heuristics reference

The `heuristics` skill is the canonical catalog of test-idea lenses — general and
web cheat sheets with their change-risk lenses, the variable catalog, and Whittaker's
Tours. **[HEURISTICS.md](HEURISTICS.md)**
is a one-page index that points into it; it deliberately does *not* duplicate the
tables, so there is a single source of truth to maintain.

## Sources & attribution

This plugin encodes **established exploratory-testing practice** — a discipline
built by the wider testing community over decades. It is a workflow and a set of
pointers, not original research; the ideas below belong to their authors, and the
plugin paraphrases them rather than reproducing their text. If it's useful, go read
the primary sources:

- **Exploratory testing as a discipline** — Cem Kaner, who coined the term and
  framed it as *simultaneous* test design, execution, and learning. **RIMGEA** and
  the bug-advocacy discipline in the `bug-advocacy` skill are his as well.
- **Charter-based, practical exploratory testing** — Elisabeth Hendrickson,
  *Explore It!* — the source of the `Explore <target> with <resources> to discover
  <information>` charter template this plugin builds on.
- **Session-Based Test Management (SBTM)** — Jonathan Bach and James Bach — the
  session sheet, the time-box, and the Task Breakdown Metrics.
- **The PROOF debrief mnemonic** (Past, Results, Obstacles, Outlook, Feelings) —
  Jonathan Bach.
- **Tours** (Business / Historical / Tourist / Entertainment / Hotel / Seedy
  districts) — James Whittaker, *Exploratory Software Testing*.
- **The Heuristic Test Strategy Model (HTSM)** — James Bach — including the SFDIPOT
  coverage lens and the quality-criteria checklist the `oracles` skill uses.

## Changelog

See [CHANGELOG.md](CHANGELOG.md). The version number is intentionally not repeated
here so this README stays accurate across releases.

## License

[MIT](LICENSE) © 2026 Jeff Morgan
