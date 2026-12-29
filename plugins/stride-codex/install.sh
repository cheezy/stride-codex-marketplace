#!/usr/bin/env bash
# install.sh — Install Stride skills and agents for Codex CLI
#
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/cheezy/stride-codex/main/install.sh | bash
#
# Or clone and run locally:
#   ./install.sh
#
# Installs globally to ~/.agents/ so skills and agents are available in all projects.
# Use --project to install into the current project directory instead.

set -euo pipefail

REPO="https://github.com/cheezy/stride-codex.git"
GLOBAL_DIR="$HOME/.agents"
MODE="global"

for arg in "$@"; do
  case "$arg" in
    --project) MODE="project" ;;
    --help|-h)
      echo "Usage: install.sh [--project]"
      echo ""
      echo "  (default)   Install globally to ~/.agents/ (available in all projects)"
      echo "  --project   Install to .agents/ in the current directory"
      exit 0
      ;;
  esac
done

if [ "$MODE" = "project" ]; then
  INSTALL_DIR=".agents"
  echo "Installing Stride for Codex CLI into .agents/ (project-local)..."
else
  INSTALL_DIR="$GLOBAL_DIR"
  echo "Installing Stride for Codex CLI into ~/.agents/ (global)..."
fi

# Require git before touching the filesystem (mirrors install.ps1).
if ! command -v git > /dev/null 2>&1; then
  echo "Error: git not found. Install git and re-run." >&2
  exit 1
fi

# Create directories
mkdir -p "$INSTALL_DIR/skills" "$INSTALL_DIR/agents" "$INSTALL_DIR/hooks"

# Clone to temp directory
TMPDIR=$(mktemp -d)
trap 'rm -rf "$TMPDIR"' EXIT

echo "Downloading from $REPO..."
git clone --quiet --depth 1 "$REPO" "$TMPDIR/stride-codex"

# Copy skills (each skill is a directory with SKILL.md)
skill_count=$(find "$TMPDIR/stride-codex/skills" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')
echo "Installing $skill_count skills..."
for skill_dir in "$TMPDIR/stride-codex/skills"/*/; do
  skill_name=$(basename "$skill_dir")
  mkdir -p "$INSTALL_DIR/skills/$skill_name"
  cp "$skill_dir/SKILL.md" "$INSTALL_DIR/skills/$skill_name/SKILL.md"
done
# A skill's sibling reference files (W3007: stride-workflow's
# optional-continuous-mode.md), which SKILL.md links to by relative path.
for ref_file in "$TMPDIR/stride-codex/skills/stride-workflow"/*.md; do
  [ "$(basename "$ref_file")" = "SKILL.md" ] && continue
  cp "$ref_file" "$INSTALL_DIR/skills/stride-workflow/$(basename "$ref_file")"
done

# Copy agents (each agent is a bare .md file, per Codex naming convention)
agent_count=$(find "$TMPDIR/stride-codex/agents" -maxdepth 1 -name '*.md' | wc -l | tr -d ' ')
echo "Installing $agent_count agents..."
cp "$TMPDIR/stride-codex/agents/"*.md "$INSTALL_DIR/agents/"

# Copy the hook surface (W2141) and the Step 0 update check (W2591). Only the
# runtime files ship — the test script stays in the repo. Codex discovers a
# plugin-bundled hooks/hooks.json by default, so without this copy the hook
# surface would be inert.
echo "Installing hooks..."
cp "$TMPDIR/stride-codex/hooks/stride-hook.sh" "$INSTALL_DIR/hooks/stride-hook.sh"
cp "$TMPDIR/stride-codex/hooks/stride-stop-gate.sh" "$INSTALL_DIR/hooks/stride-stop-gate.sh"
cp "$TMPDIR/stride-codex/hooks/hooks.json" "$INSTALL_DIR/hooks/hooks.json"
cp "$TMPDIR/stride-codex/hooks/check-plugin-current.sh" "$INSTALL_DIR/hooks/check-plugin-current.sh"
chmod +x "$INSTALL_DIR/hooks/stride-hook.sh" "$INSTALL_DIR/hooks/stride-stop-gate.sh" "$INSTALL_DIR/hooks/check-plugin-current.sh"
# Continuous mode (W3007): the wait script and the opt-in helper the
# stride-workflow skill runs from <skill-dir>/../../hooks/.
cp "$TMPDIR/stride-codex/hooks/stride-wait.sh" "$INSTALL_DIR/hooks/stride-wait.sh"
cp "$TMPDIR/stride-codex/hooks/stride-continuous.sh" "$INSTALL_DIR/hooks/stride-continuous.sh"
# Its skip list (W3326), read by the wait script and the Stop gate too.
cp "$TMPDIR/stride-codex/hooks/stride-skip-list.sh" "$INSTALL_DIR/hooks/stride-skip-list.sh"
chmod +x "$INSTALL_DIR/hooks/stride-wait.sh" "$INSTALL_DIR/hooks/stride-continuous.sh" "$INSTALL_DIR/hooks/stride-skip-list.sh"

# Record the installed version (W2591). This copy carries no plugin.json, so
# Step 0's check-plugin-current.sh reads hooks/stride-codex.version instead. A
# manifest version made of anything but digits and dots leaves no record,
# and the check then stays silent rather than guess.
VERSION_FILE="$INSTALL_DIR/hooks/stride-codex.version"
manifest=$(cat "$TMPDIR/stride-codex/.codex-plugin/plugin.json" 2>/dev/null || true)
if [[ "$manifest" =~ \"version\"[[:space:]]*:[[:space:]]*\"([0-9]+(\.[0-9]+)*)\" ]]; then
  printf '%s\n' "${BASH_REMATCH[1]}" > "$VERSION_FILE"
  echo "Recorded version ${BASH_REMATCH[1]}"
else
  rm -f "$VERSION_FILE"
  echo "Warning: no version found in plugin.json; the Step 0 update check will stay silent" >&2
fi

# Copy AGENTS.md to project root if --project, or to global dir
if [ "$MODE" = "project" ]; then
  cp "$TMPDIR/stride-codex/AGENTS.md" ./AGENTS.md
  echo "Copied AGENTS.md to project root"
else
  cp "$TMPDIR/stride-codex/AGENTS.md" "$INSTALL_DIR/AGENTS.md"
  echo "Copied AGENTS.md to $INSTALL_DIR/"
  echo ""
  echo "Note: Copy AGENTS.md to each project that uses Stride:"
  echo "  cp ~/.agents/AGENTS.md ./AGENTS.md"
fi

echo ""
echo "Stride for Codex CLI installed successfully!"
echo ""
echo "Installed:"
echo "  Skills: $(ls "$INSTALL_DIR/skills/" | wc -l | tr -d ' ') skills"
echo "  Agents: $(ls "$INSTALL_DIR/agents/"*.md 2>/dev/null | wc -l | tr -d ' ') agents"
echo "  Hooks:  $(ls "$INSTALL_DIR/hooks/" 2>/dev/null | wc -l | tr -d ' ') files"
echo ""
echo "Next steps:"
echo "  1. Add to .gitignore FIRST: .stride_auth.md, .stride/, and .exploratory/"
echo "     (.gitignore is inert for a path git already tracks, so do this before"
echo "      your first session; .exploratory/ applies when the exploratory-testing"
echo "      plugin is installed and its artifacts arrive untracked)"
echo "  2. Create .stride_auth.md with your API credentials (see README)"
echo "  3. Create .stride.md with your hook commands"
echo "  4. Register the hook. This is a loose .agents/ install, NOT a plugin"
echo "     bundle, so $INSTALL_DIR/hooks/hooks.json is not auto-discovered."
if [ "$MODE" = "project" ]; then
  echo "     Add this to .codex/hooks.json in this repo:"
else
  echo "     Add this to ~/.codex/hooks.json:"
fi
echo ""
echo '       {"hooks":{'
echo '         "PreToolUse":[{"matcher":"Bash","hooks":[{'
echo '           "type":"command","async":false,"timeout":15,'
echo "           \"command\":\"$INSTALL_DIR/hooks/stride-hook.sh pre\"}]},"
echo '           {"matcher":"Agent","hooks":[{'
echo '           "type":"command","async":false,"timeout":5,'
echo "           \"command\":\"$INSTALL_DIR/hooks/stride-hook.sh agent-step\"}]},"
echo '           {"matcher":"^request_user_input$","hooks":[{'
echo '           "type":"command","async":false,"timeout":5,'
echo "           \"command\":\"$INSTALL_DIR/hooks/stride-hook.sh user-wait\"}]},"
echo '           {"matcher":"*","hooks":[{'
echo '           "type":"command","async":false,"timeout":5,'
echo "           \"command\":\"$INSTALL_DIR/hooks/stride-hook.sh heartbeat\"}]}],"
echo '         "PostToolUse":[{"matcher":"Bash","hooks":[{'
echo '           "type":"command","async":false,"timeout":60,'
echo "           \"command\":\"$INSTALL_DIR/hooks/stride-hook.sh post\"}]},"
echo '           {"matcher":"Agent","hooks":[{'
echo '           "type":"command","async":false,"timeout":5,'
echo "           \"command\":\"$INSTALL_DIR/hooks/stride-hook.sh agent-step-post\"}]},"
echo '           {"matcher":"*","hooks":[{'
echo '           "type":"command","async":false,"timeout":5,'
echo "           \"command\":\"$INSTALL_DIR/hooks/stride-hook.sh heartbeat-post\"}]}],"
echo '         "Stop":[{"hooks":[{'
echo '           "type":"command","async":false,"timeout":10,'
echo "           \"command\":\"$INSTALL_DIR/hooks/stride-stop-gate.sh\"}]},"
echo '           {"hooks":[{'
echo '           "type":"command","async":false,"timeout":5,'
echo "           \"command\":\"$INSTALL_DIR/hooks/stride-hook.sh user-wait-stop\"}]}],"
echo '         "PermissionRequest":[{"hooks":[{'
echo '           "type":"command","async":false,"timeout":5,'
echo "           \"command\":\"$INSTALL_DIR/hooks/stride-hook.sh user-wait\"}]}],"
echo '         "PreModelRequest":[{"hooks":[{'
echo '           "type":"command","async":false,"timeout":5,'
echo "           \"command\":\"$INSTALL_DIR/hooks/stride-hook.sh user-wait-end\"}]}],"
echo '         "SubagentStop":[{"hooks":[{'
echo '           "type":"command","async":false,"timeout":5,'
echo "           \"command\":\"$INSTALL_DIR/hooks/stride-hook.sh user-wait-end\"}]}],"
echo '         "Interrupt":[{"hooks":[{'
echo '           "type":"command","async":false,"timeout":3,'
echo "           \"command\":\"$INSTALL_DIR/hooks/stride-hook.sh user-wait-end\"}]}],"
echo '         "SessionEnd":[{"hooks":[{'
echo '           "type":"command","async":false,"timeout":3,'
echo "           \"command\":\"$INSTALL_DIR/hooks/stride-hook.sh user-wait-end\"}]}]}}"
echo ""
echo "  5. Approve the hook when Codex prompts. Hook definitions are trust-hash"
echo "     pinned, so a fresh approval is required after any update that changes"
echo "     hooks/stride-hook.sh, hooks/stride-stop-gate.sh or hooks/hooks.json."
