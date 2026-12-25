# Stride for Codex — Marketplace

Marketplace catalog for [Stride](https://www.stridelikeaboss.com) plugins
targeting [OpenAI Codex](https://developers.openai.com/codex/) — a kanban-based
task management platform designed for AI coding agents.

The catalog file lives at
[`.agents/plugins/marketplace.json`](.agents/plugins/marketplace.json), and
every plugin's files are vendored in-repo under `plugins/<name>/` so a
local-source catalog entry always resolves to a real directory.

## Adding the marketplace

Register this marketplace with the Codex CLI:

```bash
codex plugin marketplace add cheezy/stride-codex-marketplace
```

Then install a plugin from it:

```bash
codex plugin install stride-codex
```

### Managing the marketplace and plugins

```bash
codex plugin marketplace list          # View registered marketplaces
codex plugin list                      # View installed plugins
codex plugin update stride-codex       # Update a plugin to the latest version
codex plugin uninstall stride-codex    # Remove a plugin
```

## Plugins

| Plugin | Version | Description |
| --- | --- | --- |
| [stride-codex](plugins/stride-codex) | 1.53.1 | Task lifecycle skills and custom agents for Stride kanban — Codex CLI edition. |
| [stride-codex-exploratory-testing](plugins/stride-codex-exploratory-testing) | 0.5.1 | Exploratory-testing skills and custom agents for Stride kanban — Codex CLI edition. |
| [stride-codex-security-review](plugins/stride-codex-security-review) | 0.2.1 | AI-powered security-review skills and custom agents for Stride kanban — Codex CLI edition. |
| [stride-codex-ideation](plugins/stride-codex-ideation) | 0.4.0 | Ideation skills and custom agents for Stride kanban — Codex CLI edition. |

The plugin list above is kept in sync with the `plugins[]` array in
[`.agents/plugins/marketplace.json`](.agents/plugins/marketplace.json), and each
version matches the vendored plugin's `.codex-plugin/plugin.json`.

### stride-codex

The core Stride task-lifecycle plugin: skills and agents for claiming, working,
reviewing, and completing kanban tasks from Codex CLI. Since 1.41.0 its deep
security review sends the reviewer's mode files and a result path, and Steps 6.5
and 6.6 send the exploratory-testing 0.3.0 contract. Since 1.42.0 its claim hook
downloads a claimed task's attachments into `.stride/attachments/<IDENTIFIER>/`,
and the explorer and reviewer read them as untrusted data; image viewing has not
been verified on any Codex CLI version. Since 1.44.0 it has an opt-in continuous
mode (`STRIDE_CONTINUOUS=1`, or ask for it) that waits for new Ready tasks and
for review decisions instead of ending the session. Since 1.45.0 that wait
long-polls the Ready queue when the server supports it
(`STRIDE_WAIT_LONG_POLL_S`, default 50 seconds, 0 turns it off). Since 1.46.0
a task that needs no review sends no diff to the server. Since 1.47.0 a
claimed task sends a heartbeat, and the agent is told to stop when the claim is
gone (`STRIDE_LIVE_REPORTING=0` turns it off). Since 1.48.0 a session with
no claimed task sends a session signal, so the board shows it between tasks
rather than Idle; only the SHA-256 of the session id is sent. Since 1.52.0 a
task's edge cases go to unit tests and never to an exploratory session; use it
with `stride-codex-exploratory-testing` 0.5.0 or later. Install it with:

```bash
codex plugin install stride-codex
```

### stride-codex-exploratory-testing

Structured, charter-based exploratory testing for Codex CLI — the "explored" half
of *Tested = Checked + Explored*. Ships six doctrine skills (orchestrator,
chartering, heuristics, oracles, bug-advocacy, session), seven command-skills
(charter, nightmare-headline, explore, recon, debrief, pair, harden), and two
agents (charter-generator, explorer) for planning charters, running budgeted
sessions against an authorized, non-production app, and debriefing and
hardening the findings. Since 0.3.0 the explorer needs `AUTHORIZED_NON_PRODUCTION`
and `ALLOWED_HOSTS` lines in its environment context, and can write its report
to a file and re-check a fixed bug in verify mode. Since 0.5.0 the
charter-generator writes no charter for an edge case of a code change; use it
with `stride-codex` 1.52.0 or later. Known issue: its installer
copies its own `AGENTS.md` over an existing one in the project root (or in
`~/.agents/`), including the security-review plugin's. Install it with:

```bash
codex plugin install stride-codex-exploratory-testing
```

### stride-codex-security-review

AI-powered, semantic (not pattern-matching) security review of code changes for
Codex CLI. Ships the `security-review-essentials` doctrine skill, the
`stride-security-review` command-equivalent skill (full flag parity — `--full`,
`--json`, `--sarif`, `--maestro`, `--rci`, `--baseline`, `--update-baseline`,
`--patches`, `--base`, `--fail-on`, and `--considerations`), and the
`security-reviewer` agent, which reviews against seven framework rule packs plus
Web-defense, supply-chain, CI/CD and MAESTRO agentic packs that the skill sends it. Returns
severity-graded JSON findings and per-consideration mitigated/partial/unmitigated
verdicts. Since 0.2.1 its reproduction probe ends the snippet it starts and its
process group and looks no tool up through an empty or relative `PATH` entry; the
Linux `bwrap` path has not been run on any host. Known issue: its installer
copies its own `AGENTS.md` over an existing one in the project root (or in
`~/.agents/`). Install it with:

```bash
codex plugin install stride-codex-security-review
```

## How the catalog works

`.agents/plugins/marketplace.json` follows the Codex marketplace schema:

```json
{
  "name": "stride-codex-marketplace",
  "interface": {
    "displayName": "Stride for Codex"
  },
  "plugins": [
    {
      "name": "stride-codex",
      "source": { "source": "local", "path": "./plugins/stride-codex" },
      "policy": { "installation": "AVAILABLE", "authentication": "ON_INSTALL" },
      "category": "Productivity"
    }
  ]
}
```

Each plugin entry uses a `local` source whose `path` is an in-repo relative
directory containing the vendored plugin (including its
`.codex-plugin/plugin.json` manifest). The `policy` block controls install
availability and when authentication is requested; `category` groups the plugin
in the marketplace UI.

## Maintenance

Re-syncing a plugin to a newer version, or adding a new plugin to the catalog,
follows the documented process in [RELEASE.md](RELEASE.md) (re-vendor with
`rsync`, add/update the `plugins[]` entry, validate, secret-scan, push,
release).

## License

[MIT](LICENSE) © 2026 Jeff Morgan
