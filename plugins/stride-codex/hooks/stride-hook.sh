#!/usr/bin/env bash
#
# stride-hook.sh — Codex CLI hook surface for Stride (W2141)
#
# Records `.stride/.loop-state.json` after a successful Stride completion and
# clears it on any claim. That file is the evidence the Stop-hook gate (W2142)
# reads; THE HOOK writes it, never the agent, because an agent-written marker
# is exactly as skippable as the instruction it replaces. A successful claim
# also leaves the claim pointer (W2181) and the claimed task's own record,
# `.stride/.task-<IDENTIFIER>.json` (W2589), and downloads the claimed task's
# attachments into `.stride/attachments/<STEM>/` (W2528). That download never
# executes or unpacks an attachment, and property 1 below still holds for it.
# The script's only other network calls are the claim heartbeat (W3250, a port
# of stride W3188/W3189) and the session signal (W3262, a port of stride
# W3261): the `heartbeat` and `heartbeat-post` phases, which never read stdin
# and post at most once a minute - the heartbeat while a task is claimed, the
# session signal while none is; and the posts to a claimed task's activity
# route: the step events (W3274), the hook outcomes (W3282) and the waiting
# signal (W3389).
#
# Three properties a later reader must not undo:
#
#   1. The `post` phase writes NOTHING to stdout, with one exception, and
#      always exits 0. Codex parses a hook's stdout as a control document, so a
#      stray line from the recorder could be read as a decision. Every
#      diagnostic goes to stderr. The exception (D514) is one fixed document
#      after a claim whose claim id could not be saved: the agent must repair
#      that, stderr does not reach it, and the document carries no decision.
#
#      This is PHASE-SCOPED as of W2181, and the scoping is the whole point.
#      The `pre` phase exists precisely to put a control document on stdout —
#      that is the only way a hook refuses a tool call — and it exits 2. Read
#      property 1 as "the recorder never decides"; it was never a claim that
#      this file may not carry a refuser. The two phases share a process and
#      nothing else: `pre` returns before any recorder state is touched, and
#      `post` never reaches the guard.
#
#      The `heartbeat` phase (PreToolUse, every tool) writes nothing to stdout
#      either. The `heartbeat-post` phase (PostToolUse, every tool) prints one
#      thing only, and only once after a 409 took the claim away: the fixed
#      stop-message document, which carries no decision and blocks nothing.
#      `user-wait` (PermissionRequest, and PreToolUse for a question),
#      `user-wait-end` and `user-wait-stop` (Stop) print nothing at all: output there would answer the
#      user's own prompt.
#
#   2. It never reads `.stride/.last-api-response.json`. See
#      own_call_response_payload below — that file is the documented hazard
#      this port was built to avoid, and it is LIVE here because the Codex
#      skills already tee into it.
#
#   3. It executes NO `.stride.md` section. Codex's agent still runs those
#      manually per AGENTS.md / README.md, and those instructions remain
#      correct. This script is a recorder, not an executor.
#
# DELIBERATELY OMITTED from the canonical port, so a later parity audit reads
# these as decisions rather than gaps:
#   - `.stride.md` section execution (`run_stride_section`) — see 3 above.
#     So the heartbeat between a section's commands has no runner here: the
#     agent runs each command as its own shell call, and each call heartbeats.
#   - The env cache (`.stride-env-cache`) and `apply_env_lines`. The heartbeat
#     keeps only TASK_ID, TASK_CLAIM_ID and AGENT_NAME, in env-cache form, in
#     `.stride/.heartbeat-claim` (W3250).
#   - Per-file diff capture and `self_heal_changed_files_upload`.
#   - `after_goal` routing and `export_after_goal_env`.
#   - The sub-skill activation gate (Codex has no equivalent tool event).
#   - The `after_doing` blocking path. The `pre` phase LEFT this list in
#     W2181: it now carries the stdout-preservation guard. What stays omitted
#     is running a `.stride.md` section from it — `pre` refuses or permits and
#     does nothing else.
#   - The Tier-2 canonical-snapshot recovery branch, and any RESPONSE_FILE
#     constant — deliberate, and the point of this file. See below.
#   - The `.ps1` twin. Windows records no loop state until it ships.
#
# Exit codes: always 0. This is a gate input, not a correctness dependency.

set -uo pipefail

PHASE="${1:-}"

# NOTE: unlike the Gemini port, there is deliberately NO `.stride.md` existence
# gate here. That port exits early when the file is absent because its hook's
# only job is executing sections. This hook's only job is the loop-state
# record, which must be written whether or not the project defines any hook
# sections at all.

[ -n "$PHASE" ] || exit 0

# (D601) A project folder can hold files someone else made, so no write to the
# plugin's state may follow a link out of it. Every state file in .stride is
# written through these helpers.

# True while .stride may be used: a real directory, or absent. A link, or
# anything else of that name, is never used, and nothing is then recorded.
stride_dir_ok() {
  [ ! -L "$PROJECT_DIR/.stride" ] || return 1
  [ ! -e "$PROJECT_DIR/.stride" ] || [ -d "$PROJECT_DIR/.stride" ]
}

stride_dir_make() {
  stride_dir_ok && mkdir -p "$PROJECT_DIR/.stride" 2>/dev/null
}

# Renames the finished temporary file $1 onto the state file $2. A link at $2 is
# removed first: mv replaces a link to a file, but moves INTO a linked
# directory. On failure (a directory at $2, say) $1 is removed.
stride_state_commit() {
  [ -L "$2" ] && rm -f "$2" 2>/dev/null
  if [ ! -L "$2" ] && [ ! -d "$2" ] && mv -f "$1" "$2" 2>/dev/null; then
    return 0
  fi
  rm -f "$1" 2>/dev/null
  return 1
}

# Writes stdin to the state file $1 through a temporary file and a rename.
stride_state_write() {
  local _sw_tmp
  if ! stride_dir_make || ! _sw_tmp=$(mktemp "$PROJECT_DIR/.stride/state.XXXXXX" 2>/dev/null); then
    cat > /dev/null 2>&1
    return 1
  fi
  if ! cat > "$_sw_tmp" 2>/dev/null; then
    rm -f "$_sw_tmp" 2>/dev/null
    return 1
  fi
  stride_state_commit "$_sw_tmp" "$1"
}

# Appends stdin to the state file $1 only while it is a regular file; anything
# else is replaced, never written through.
stride_state_append() {
  if stride_dir_ok && [ -f "$1" ] && [ ! -L "$1" ]; then
    cat >> "$1" 2>/dev/null
  else
    stride_state_write "$1"
  fi
}

# Writes $3 to the state file $1 and says so on stderr when it cannot. $2 names
# the record in that message.
stride_record() {
  if [ -L "$PROJECT_DIR/.stride" ]; then
    printf 'stride-hook: .stride is a symlink; not recording %s\n' "$2" >&2
  elif [ ! -L "$1" ] && [ -e "$1" ] && [ ! -f "$1" ]; then
    printf 'stride-hook: the path of %s is not a regular file; not recording it\n' "$2" >&2
  else
    printf '%s\n' "$3" | stride_state_write "$1" \
      || printf 'stride-hook: could not write %s; continuing\n' "$2" >&2
  fi
  return 0
}

# The skills' own commands write files in .stride with a plain > or tee, which
# would follow a link. So the hook removes the links in it before every Bash
# command, whatever their names, and those one folder down. Real files stay.
# attachments is left alone: a download through a link there is refused below.
# The two snapshot files the skills' capture command writes go the same way.
stride_agent_links_clear() {
  local _al
  for _al in .stride-changed-files.json .stride-changed-files.json.tmp; do
    [ -L "$PROJECT_DIR/$_al" ] && rm -f "$PROJECT_DIR/$_al" 2>/dev/null
  done
  stride_dir_ok && [ -d "$PROJECT_DIR/.stride" ] || return 0
  find "$PROJECT_DIR/.stride/" -maxdepth 2 \
    \( -path '*/.stride/attachments' -o -path '*/.stride//attachments' \) -prune \
    -o -type l -exec rm -f {} + > /dev/null 2>&1 || :
  return 0
}

# --- (W3250) Heartbeat-only path, a port of stride W3188 and W3189 ----------
# hooks.json runs `stride-hook.sh heartbeat` before every tool call and
# `stride-hook.sh heartbeat-post` after it (matcher "*"), so a working agent
# keeps its claimed task's signal fresh and its claim extended with no
# background process and no instruction it could skip. The block sits ABOVE
# `INPUT=$(cat)` and every other definition on purpose.
#
# THIS PATH NEVER READS STDIN. The hook input carries the tool input, and the
# tool input can hold a token. So the project root is found here WITHOUT the
# event's `.cwd` (the D410 block below reads it from stdin): CODEX_PROJECT_DIR,
# then CLAUDE_PROJECT_DIR, then the nearest directory at or above $PWD holding
# .stride.md. No root, no heartbeat.
#
# The claimed task is read from .stride/.heartbeat-claim, which the claim arm
# below writes from the claim's own response in the env-cache form
# (TASK_ID, TASK_CLAIM_ID, AGENT_NAME). This port keeps no .stride-env-cache,
# so ENV_CACHE names that file and the functions below stay the stride
# functions. From STRIDE_HEARTBEAT_INTERVAL to the end of the dispatch, this
# block is stride/hooks/stride-hook.sh's W3188/W3189/W3261 block verbatim
# except for the manifest path (.codex-plugin) and client.plugin
# ("stride-codex", in both bodies); test-stride-hook.sh Group 45 holds that
# parity.
#
# (W3262) While no task is claimed the same phases send the session signal
# instead: POST /api/agent_sessions/signal with the SHA-256 of the session id,
# never the id. This path cannot read the id, so the stdin-reading Bash
# pre/post path stores its hash in .stride/.session-key (write_session_key
# below), and a successful completion records its claim in
# .stride/.heartbeat-completed (record_completed_claim), so the claim record
# kept for after_goal counts as no claim. Codex has no section runner, so the
# signal never carries an activity.
#
# Codex runs no `.stride.md` section from a hook (property 3 above), so there
# is no section runner to heartbeat between commands; the skills have the
# agent run each hook command as its own shell call, and each of those calls
# fires this heartbeat. See README.md "The heartbeat".
case "$PHASE" in
  heartbeat | heartbeat-post | agent-step | agent-step-post | hook-outcome | user-wait | user-wait-end | user-wait-stop)
    PROJECT_DIR="${CODEX_PROJECT_DIR:-${CLAUDE_PROJECT_DIR:-}}"
    if [ -z "$PROJECT_DIR" ]; then
      _walk="$PWD"
      while [ -n "$_walk" ] && [ "$_walk" != "/" ]; do
        if [ -f "$_walk/.stride.md" ]; then
          PROJECT_DIR=$(CDPATH= cd -- "$_walk" 2>/dev/null && pwd -P) || PROJECT_DIR=""
          [ -n "$PROJECT_DIR" ] || PROJECT_DIR="$_walk"
          break
        fi
        _up=$(dirname -- "$_walk")
        [ "$_up" != "$_walk" ] || break
        _walk=$_up
      done
    fi
    [ -n "$PROJECT_DIR" ] || exit 0
    STRIDE_MD="$PROJECT_DIR/.stride.md"
    ENV_CACHE="$PROJECT_DIR/.stride/.heartbeat-claim"
    # (D601) A .stride that is a link is never used, so nothing is sent.
    stride_dir_ok || exit 0
    ;;
esac

# (W3331) The six reason codes a skipped step event may carry. stride defines
# this list further down, outside the block Group 45 holds to stride's bytes,
# so the port defines it here, above that block: the step functions read it
# under `set -u`.
STRIDE_STEP_REASON_CODES='["decision_matrix_skip","ran_inline","hook_body_empty","subsumed_by_task_spec","folded_into_prior_step","matrix_deviation"]'
# (D601) At most 200 code points, cut back to the end of the last whole word (a
# run with no space, tab, CR or LF): half a secret would pass the server's
# redaction. Empty when the first word is longer than that.
STRIDE_JQ_WORD_CUT='def word_cut: if length > 200 then (if (.[200:201] | test("^[ \t\r\n]")) then .[0:200] else (.[0:200] | sub("[^ \t\r\n]+$"; "")) end | sub("[ \t\r\n]+$"; "")) else . end;'
# (W3282) The activity-post state the block below reads and writes, declared
# for `set -u` for the same reason. STRIDE_ACTIVITY_DOWN is set once a
# foreground post got no answer, STRIDE_ACTIVITY_SPENT_MS is what one hook
# run's foreground posts have taken of their shared 2 seconds, and the rest are
# stride's gate and outcome variables.
STRIDE_ACTIVITY_DOWN=0
STRIDE_ACTIVITY_SPENT_MS=0
STRIDE_POST_MS=0
STRIDE_POST_MAX_S=2
STRIDE_REVIEW_HELD_TID=""
STRIDE_GATE_TID=""
STRIDE_GATE_CID=""
STRIDE_OUTCOME_STEP=""
STRIDE_OUTCOME_TID=""
STRIDE_OUTCOME_CID=""
STRIDE_OUTCOME_ATTEMPT=""
STRIDE_OUTCOME_REVIEW=""
# (W3389) The status code of the last activity post, read by the waiting signal.
STRIDE_POST_CODE=""

STRIDE_HEARTBEAT_INTERVAL=60
STRIDE_HEARTBEAT_UA='curl/8.0 (stride-heartbeat)'
# (W3189) The fixed text an agent receives once its claim is gone. ASCII on
# purpose: stride-hook.ps1 has no BOM, so Windows PowerShell 5.1 would misread
# an em dash, and both twins must print the same bytes. Nothing from the
# server's response is ever added to it.
STRIDE_STOP_NOTICE='this task is no longer yours - stop and run the next-task step'

# True when STRIDE_LIVE_REPORTING turns reporting off: 0, false, off or no, in
# any case. Unset or anything else leaves it on (decision 20: no feature flag).
stride_live_reporting_env_off() {
  case "${STRIDE_LIVE_REPORTING:-}" in
    0 | [Ff][Aa][Ll][Ss][Ee] | [Oo][Ff][Ff] | [Nn][Oo]) return 0 ;;
  esac
  return 1
}

# True when .stride.md holds a `live_reporting: off` line (or false, no, 0)
# outside a ``` fence. Fenced lines are hook commands, never settings.
stride_live_reporting_file_off() {
  [ -f "$STRIDE_MD" ] || return 1
  LC_ALL=C awk '
    /^[ \t]*```/ { fence = !fence; next }
    !fence {
      line = tolower($0)
      sub(/\r$/, "", line)
      if (line ~ /^live_reporting:[ \t]*(off|false|no|0)[ \t]*$/) { found = 1; exit }
    }
    END { exit(found ? 0 : 1) }
  ' "$STRIDE_MD" 2>/dev/null
}

# Prints TASK_ID, TASK_CLAIM_ID and AGENT_NAME from the env cache, one per
# line, each empty when absent. Quote-aware: a multi-line TASK_DESCRIPTION is
# task text, so a continuation line inside it that reads `TASK_ID='1'` is a
# forgery and is skipped. Only single-line values with no embedded quote are
# taken; the last top-level record wins, as `source` would have it.
stride_heartbeat_read_cache() {
  LC_ALL=C awk -v q="'" '
    function scan(s,   i, c) {
      for (i = 1; i <= length(s); i++) {
        c = substr(s, i, 1)
        if (inq) { if (c == q) inq = 0 }
        else if (esc) { esc = 0 }
        else if (c == "\\") { esc = 1 }
        else if (c == q) { inq = 1 }
      }
    }
    function val(s,   v) {
      v = substr(s, index(s, "=") + 1)
      sub(/\r$/, "", v)
      if (length(v) >= 2 && substr(v, 1, 1) == q && substr(v, length(v), 1) == q) {
        v = substr(v, 2, length(v) - 2)
        if (index(v, q) == 0) return v
      }
      return ""
    }
    BEGIN { inq = 0; esc = 0 }
    {
      if (!inq) {
        if (substr($0, 1, 8) == "TASK_ID=") tid = val($0)
        else if (substr($0, 1, 14) == "TASK_CLAIM_ID=") cid = val($0)
        else if (substr($0, 1, 11) == "AGENT_NAME=") agent = val($0)
      }
      scan($0)
    }
    # A closing "." line, so an empty AGENT_NAME survives the strip of
    # trailing newlines by command substitution and cannot shift the claim
    # id into its place.
    END { printf "%s\n%s\n%s\n.\n", tid, cid, agent }
  ' "$ENV_CACHE" 2>/dev/null
}

# True (0) when a heartbeat is due: the stamp is missing, unreadable, not a
# number, more than STRIDE_HEARTBEAT_INTERVAL seconds old, or in the future
# (a future stamp would otherwise silence the heartbeat until the clock caught
# up, so it costs at most one extra post and is rewritten).
stride_heartbeat_due() {
  local _stamp="$1" _now="$2" _last="" _age
  [ -f "$_stamp" ] || return 0
  { IFS= read -r _last < "$_stamp"; } 2>/dev/null || :
  _last=${_last%$'\r'}
  case "$_last" in
    '' | *[!0-9]*) return 0 ;;
  esac
  [ "${#_last}" -le 12 ] || return 0
  _age=$(( _now - _last ))
  [ "$_age" -gt "$STRIDE_HEARTBEAT_INTERVAL" ] && return 0
  [ "$_age" -lt 0 ] && return 0
  return 1
}

# The plugin version from .codex-plugin/plugin.json beside this script, or
# empty. Read with sed rather than jq, which may be missing.
stride_plugin_version() {
  local _dir _manifest _v=""
  _dir=$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd) || return 0
  _manifest="$_dir/../.codex-plugin/plugin.json"
  [ -f "$_manifest" ] || return 0
  _v=$(sed -n 's/^[[:space:]]*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*$/\1/p' "$_manifest" 2>/dev/null | head -n 1)
  case "$_v" in
    '' | *[!0-9A-Za-z.+-]*) return 0 ;;
  esac
  [ "${#_v}" -le 40 ] || return 0
  printf '%s' "$_v"
}

# The request body: compact JSON in a fixed key order, built by hand so the
# PowerShell twin can produce the same bytes. agent_name and client are left
# out rather than escaped when their value is outside a JSON-safe charset.
# (W3273) $4, optional, is the events list without its brackets, for a step
# event; the heartbeat passes none and its bytes are unchanged.
stride_heartbeat_body() {
  local _cid="$1" _agent="$2" _ver="$3" _events="${4:-}" _body
  [ -n "$_events" ] || _events='{"step":"heartbeat"}'
  _body="{\"claim_id\":$_cid"
  case "$_agent" in
    '' | *[!A-Za-z0-9\ ._:\(\)/+-]*) : ;;
    *) [ "${#_agent}" -le 255 ] && _body="$_body,\"agent_name\":\"$_agent\"" ;;
  esac
  _body="$_body,\"events\":[$_events]"
  [ -n "$_ver" ] && _body="$_body,\"client\":{\"plugin\":\"stride-codex\",\"version\":\"$_ver\"}"
  printf '%s}' "$_body"
}

# (D599) curl's options that keep a request to this computer out of a proxy,
# for an http address only: the resolvers let http through for this computer
# alone, and --noproxy would replace the user's own no_proxy list for https.
# Used unquoted, so that it adds two arguments or none.
stride_no_proxy() {
  case "$1" in http://*) printf '%s' '--noproxy localhost,127.0.0.1' ;; esac
}

# The production API URL and token from .stride_auth.md, and nothing else: no
# fallback to the tool input, whose text a project can shape. Every request
# this script makes takes them from here (D599), and a caller that gets an
# empty URL or token sends nothing. Each is validated so a CR or LF can never
# reach a header.
stride_heartbeat_auth_url() {
  local _auth="$PROJECT_DIR/.stride_auth.md" _url=""
  [ -f "$_auth" ] || return 0
  _url=$(grep -E '\*\*API URL:\*\*' "$_auth" 2>/dev/null | grep -oE '`https?://[^`]*|https?://[^`<>)"[:space:]]+' | head -n 1 | tr -d '`')
  _url=${_url%/}
  printf '%s' "$_url" | grep -qE '^https?://[A-Za-z0-9._:-]+(/[A-Za-z0-9._/-]*)?$' || return 0
  # Plain http only to a loopback API: the token rides in every heartbeat, so
  # it never crosses a network in clear. The host is anchored exactly, as the
  # attachment fetch anchors it (that rule also admits [::1], which this URL
  # charset cannot carry), with an optional port and path; a prefix match
  # would admit a DNS name such as 127.0.0.1.example.com.
  case "$_url" in
    https://*) ;;
    *) printf '%s' "$_url" | grep -qE '^http://(localhost|127\.0\.0\.1)(:[0-9]+)?(/[A-Za-z0-9._/-]*)?$' || return 0 ;;
  esac
  printf '%s' "$_url"
}

stride_heartbeat_auth_token() {
  local _auth="$PROJECT_DIR/.stride_auth.md" _tok=""
  [ -f "$_auth" ] || return 0
  _tok=$(grep -E '\*\*API Token:\*\*' "$_auth" 2>/dev/null | grep -oE '`[^`]+`' | head -n 1 | tr -d '`')
  case "$_tok" in
    '' | *[!A-Za-z0-9._~+/=-]*) return 0 ;;
  esac
  printf '%s' "$_tok"
}

# One line to .stride/heartbeat.log, which is rotated once past 64 KiB. Only
# fixed fields are ever written: task id, HTTP status, curl exit and a server
# error code of [a-z_]. Never the token, a header or a response body.
stride_heartbeat_log() {
  local _dir="$PROJECT_DIR/.stride" _log _size
  _log="$_dir/heartbeat.log"
  stride_dir_make || return 0
  if [ -f "$_log" ]; then
    _size=$(wc -c < "$_log" 2>/dev/null | tr -d ' ')
    case "$_size" in
      '' | *[!0-9]*) : ;;
      *) [ "$_size" -gt 65536 ] && stride_state_commit "$_log" "$_log.1" ;;
    esac
  fi
  printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null)" "$1" \
    | stride_state_append "$_log" || :
}

# (W3189) True for the 409 codes that mean this agent no longer holds the
# claim. Any other 409 still stops the heartbeat, with no notice.
stride_heartbeat_stop_code_notifies() {
  case "$1" in
    claim_released | claim_expired | not_claim_holder) return 0 ;;
  esac
  return 1
}

# (W3189) Leaves .stride/.heartbeat-notice holding "tid:cid code", written to a
# temp file and moved so a reader never sees half a line.
stride_heartbeat_record_notice() {
  printf '%s:%s %s\n' "$1" "$2" "$3" | stride_state_write "$PROJECT_DIR/.stride/.heartbeat-notice" || :
  return 0
}

# (W3189) The one line the PostToolUse heartbeat prints for a stop notice:
# exit 0 with additionalContext for the model and systemMessage for the user.
# No decision or continue key, so the tool call is never blocked.
stride_heartbeat_stop_json() {
  printf '{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"%s"},"systemMessage":"%s"}\n' \
    "$STRIDE_STOP_NOTICE" "$STRIDE_STOP_NOTICE"
}

# (W3189) Hands a pending stop notice to the agent exactly once. The notice is
# claimed by renaming it, so of two heartbeats racing only one prints. It is
# printed only while the env cache still names the same task:claim pair; a
# notice for an older claim (the task was claimed again since) is dropped.
# Runs before the due check and whatever STRIDE_LIVE_REPORTING says: a notice
# exists only because a heartbeat went out, and the agent must still stop.
stride_heartbeat_deliver_notice() {
  local _dir="$PROJECT_DIR/.stride" _notice _taken _line="" _pair _out _tid _rest _cid
  _notice="$_dir/.heartbeat-notice"
  [ -f "$_notice" ] || return 0
  stride_dir_ok || return 0
  _taken="$_dir/.heartbeat-notice-taken.$$"
  [ ! -e "$_taken" ] && [ ! -L "$_taken" ] || return 0
  mv "$_notice" "$_taken" 2>/dev/null || return 0
  { IFS= read -r _line < "$_taken"; } 2>/dev/null || :
  rm -f "$_taken" 2>/dev/null
  _line=${_line%$'\r'}
  _pair=${_line%% *}
  [ -f "$ENV_CACHE" ] || return 0
  _out=$(stride_heartbeat_read_cache) || return 0
  _tid=${_out%%$'\n'*}
  _rest=${_out#*$'\n'}
  _cid=${_rest%%$'\n'*}
  [ -n "$_tid" ] && [ -n "$_cid" ] || return 0
  [ "$_pair" = "$_tid:$_cid" ] || return 0
  stride_heartbeat_stop_json
  return 0
}

# (W3280) curl's %{time_total} ($1, seconds with a fraction) as whole
# milliseconds, or 0 when it is not a number.
stride_seconds_to_ms() {
  local _s="${1%%.*}" _f=""
  case "$1" in *.*) _f=${1#*.} ;; esac
  _f="${_f}000"
  _f=${_f:0:3}
  case "$_s" in '' | *[!0-9]*) printf '0'; return 0 ;; esac
  case "$_f" in *[!0-9]*) printf '0'; return 0 ;; esac
  [ "${#_s}" -le 6 ] || { printf '0'; return 0; }
  printf '%s' $(( 10#$_s * 1000 + 10#$_f ))
}

# The post itself, run in the background by stride_heartbeat_main. The token
# reaches curl on stdin (-H @-), never in its argv, the stride-wait.sh pattern.
# (W3273) $6, optional, is the step a step event reports (claim or complete):
# its log lines name it, and an accepted step post also refreshes the heartbeat
# stamp, since it proved the claim alive just as a heartbeat would.
# (W3280) $7, optional, is `nonotice`: a 409 then stops the pair as usual but
# leaves no stop notice, for a before_review post after a completion. A post
# that gets no answer sets STRIDE_ACTIVITY_DOWN, and every post sets
# STRIDE_POST_MS to the time curl took; only a foreground call carries either
# back to this hook run. Its curl limit is STRIDE_POST_MAX_S seconds (2 unless
# stride_step_post lowers it).
stride_heartbeat_send() {
  local _tid="$1" _cid="$2" _body="$3" _url="$4" _tok="$5" _label="${6:-}" _notice="${7:-}"
  local _dir="$PROJECT_DIR/.stride" _resp _bodyf _code _rc _err _who _now _w _max
  _max=${STRIDE_POST_MAX_S:-2}
  case "$_max" in 1 | 2) : ;; *) _max=2 ;; esac
  STRIDE_POST_MS=0
  _who="task=$_tid${_label:+ step=$_label}"
  command -v curl > /dev/null 2>&1 || { stride_heartbeat_log "$_who error=curl_missing"; return 0; }
  _resp=$(umask 077 && mktemp "$_dir/.heartbeat-resp.XXXXXX" 2>/dev/null) || return 0
  # (W3273) The body reaches curl from a 0600 file, never its argv: a step
  # post's body holds agent-written reasons, which argv would show to any
  # local user listing processes for as long as the post runs.
  _bodyf=$(umask 077 && mktemp "$_dir/.heartbeat-body.XXXXXX" 2>/dev/null) || { rm -f "$_resp"; return 0; }
  printf '%s' "$_body" > "$_bodyf" 2>/dev/null || { rm -f "$_resp" "$_bodyf"; return 0; }
  _w=$(printf 'Authorization: Bearer %s\n' "$_tok" | curl -q -sS --globoff $(stride_no_proxy "$_url") --proto '=http,https' \
    --connect-timeout "$_max" --max-time "$_max" -X POST -A "$STRIDE_HEARTBEAT_UA" \
    -H 'Content-Type: application/json' -H @- --data-binary "@$_bodyf" \
    -o "$_resp" -w '%{http_code} %{time_total}' "$_url/api/tasks/$_tid/activity" 2>/dev/null)
  _rc=$?
  rm -f "$_bodyf" 2>/dev/null
  _code=${_w%% *}
  case "$_w" in *' '*) STRIDE_POST_MS=$(stride_seconds_to_ms "${_w#* }") ;; esac
  case "$_code" in
    [0-9][0-9][0-9]) : ;;
    *) _code=000 ;;
  esac
  STRIDE_POST_CODE=$_code
  [ "$_code" = "000" ] && STRIDE_ACTIVITY_DOWN=1
  _err=$(grep -oE '"error"[[:space:]]*:[[:space:]]*"[a-z_]{1,40}"' "$_resp" 2>/dev/null | head -n 1 | sed 's/.*"\([a-z_]*\)"$/\1/')
  case "$_code" in
    2[0-9][0-9])
      rm -f "$_dir/.heartbeat-404" 2>/dev/null
      # The directive is read and ignored while it is null (design section 14.1).
      grep -qE '"directive"[[:space:]]*:[[:space:]]*null' "$_resp" 2>/dev/null \
        || stride_heartbeat_log "$_who http=$_code directive_ignored"
      if [ -n "$_label" ]; then
        _now=$(date +%s 2>/dev/null)
        case "$_now" in
          '' | *[!0-9]*) : ;;
          *) stride_heartbeat_stamp "$_dir/.heartbeat-last" "$_now" || : ;;
        esac
      fi
      ;;
    404)
      # An older server has no activity route: say so once, not every minute.
      if [ ! -f "$_dir/.heartbeat-404" ]; then
        stride_state_write "$_dir/.heartbeat-404" < /dev/null || :
        stride_heartbeat_log "$_who http=404 error=${_err:-not_found} (logged once)"
      fi
      ;;
    409)
      # The claim is gone (released, expired or another holder's): stop for
      # this task:claim pair, so a completed task is not posted every minute.
      # (W3189) The three claim-gone codes also leave a notice the next
      # PostToolUse heartbeat hands to the agent as its stop message.
      [ "$_notice" != "nonotice" ] && stride_heartbeat_stop_code_notifies "$_err" \
        && stride_heartbeat_record_notice "$_tid" "$_cid" "$_err"
      printf '%s:%s\n' "$_tid" "$_cid" | stride_state_write "$_dir/.heartbeat-stopped" || :
      stride_heartbeat_log "$_who http=409 error=${_err:-conflict} stopped"
      ;;
    *)
      stride_heartbeat_log "$_who http=$_code curl_exit=$_rc${_err:+ error=$_err}"
      ;;
  esac
  rm -f "$_resp" 2>/dev/null
  return 0
}

# (W3261) SHA-256 of a string as 64 lowercase hex characters, or empty when no
# tool exists. The string reaches the tool on stdin, never in its argv.
stride_sha256_text() {
  local _out=""
  if command -v shasum > /dev/null 2>&1; then
    _out=$(printf '%s' "$1" | shasum -a 256 2>/dev/null) || _out=""
  elif command -v sha256sum > /dev/null 2>&1; then
    _out=$(printf '%s' "$1" | sha256sum 2>/dev/null) || _out=""
  elif command -v openssl > /dev/null 2>&1; then
    _out=$(printf '%s' "$1" | openssl dgst -sha256 -r 2>/dev/null) || _out=""
  fi
  _out="${_out%%[!0-9a-fA-F]*}"
  [ "${#_out}" -eq 64 ] || return 0
  printf '%s' "$_out" | tr 'A-F' 'a-f'
}

# (W3261) True when a runtime session id is safe to hash: 1 to 64 characters
# of [A-Za-z0-9_.:-], the loop-state charset.
stride_session_id_ok() {
  [ -n "${1:-}" ] || return 1
  [ "${#1}" -le 64 ] || return 1
  case "$1" in
    *[!A-Za-z0-9_.:-]*) return 1 ;;
  esac
  return 0
}

# (W3261) The session key: the SHA-256 hex of the runtime session id, never the
# id itself. CLAUDE_SESSION_ID wins, because it belongs to this process; else
# the hash the stdin-reading Bash path left in .stride/.session-key. This path
# never reads the hook input, so it cannot read .session_id itself.
stride_session_key() {
  local _key="" _file="$PROJECT_DIR/.stride/.session-key"
  if stride_session_id_ok "${CLAUDE_SESSION_ID:-}"; then
    _key=$(stride_sha256_text "$CLAUDE_SESSION_ID")
  elif [ -f "$_file" ]; then
    { IFS= read -r _key < "$_file"; } 2>/dev/null || :
    _key=${_key%$'\r'}
  fi
  case "$_key" in
    *[!0-9a-f]*) return 0 ;;
  esac
  [ "${#_key}" -eq 64 ] || return 0
  printf '%s' "$_key"
}

# (W3261) The session-signal body: compact JSON in a fixed key order, built by
# hand as stride_heartbeat_body is, so the PowerShell twin sends the same bytes.
stride_session_signal_body() {
  local _key="$1" _agent="$2" _activity="$3" _ver="$4" _body
  _body="{\"session_key\":\"$_key\""
  case "$_agent" in
    '' | *[!A-Za-z0-9\ ._:\(\)/+-]*) : ;;
    *) [ "${#_agent}" -le 255 ] && _body="$_body,\"agent_name\":\"$_agent\"" ;;
  esac
  case "$_activity" in
    after_review | after_goal) _body="$_body,\"activity\":\"$_activity\"" ;;
  esac
  [ -n "$_ver" ] && _body="$_body,\"client\":{\"plugin\":\"stride-codex\",\"version\":\"$_ver\"}"
  printf '%s}' "$_body"
}

# (W3261) The session signal itself, run in the background. Same curl, the
# same User-Agent and the token on stdin, as stride_heartbeat_send. It never
# writes a stop notice and never stops anything: a session has no claim to lose.
stride_session_signal_send() {
  local _body="$1" _url="$2" _tok="$3"
  local _dir="$PROJECT_DIR/.stride" _resp _code _rc _err
  command -v curl > /dev/null 2>&1 || { stride_heartbeat_log "signal error=curl_missing"; return 0; }
  _resp=$(umask 077 && mktemp "$_dir/.heartbeat-resp.XXXXXX" 2>/dev/null) || return 0
  _code=$(printf 'Authorization: Bearer %s\n' "$_tok" | curl -q -sS --globoff $(stride_no_proxy "$_url") --proto '=http,https' \
    --connect-timeout 2 --max-time 2 -X POST -A "$STRIDE_HEARTBEAT_UA" \
    -H 'Content-Type: application/json' -H @- --data-binary "$_body" \
    -o "$_resp" -w '%{http_code}' "$_url/api/agent_sessions/signal" 2>/dev/null)
  _rc=$?
  case "$_code" in
    [0-9][0-9][0-9]) : ;;
    *) _code=000 ;;
  esac
  _err=$(grep -oE '"error"[[:space:]]*:[[:space:]]*"[a-z_]{1,40}"' "$_resp" 2>/dev/null | head -n 1 | sed 's/.*"\([a-z_]*\)"$/\1/')
  case "$_code" in
    2[0-9][0-9])
      rm -f "$_dir/.session-signal-404" 2>/dev/null
      grep -qE '"directive"[[:space:]]*:[[:space:]]*null' "$_resp" 2>/dev/null \
        || stride_heartbeat_log "signal http=$_code directive_ignored"
      ;;
    404)
      # An older server has no signal route: say so once, not every minute.
      if [ ! -f "$_dir/.session-signal-404" ]; then
        # Through a temp file and a rename, so a planted symlink is replaced,
        # never followed.
        stride_heartbeat_stamp "$_dir/.session-signal-404" 1 || :
        stride_heartbeat_log "signal http=404 error=${_err:-not_found} (logged once)"
      fi
      ;;
    *)
      stride_heartbeat_log "signal http=$_code curl_exit=$_rc${_err:+ error=$_err}"
      ;;
  esac
  rm -f "$_resp" 2>/dev/null
  return 0
}

# (W3261) Writes $2 to the stamp file $1 through a temp file and a rename.
# Fails (1) when it cannot, so the caller sends nothing.
stride_heartbeat_stamp() {
  local _tmp
  stride_dir_make || return 1
  _tmp=$(mktemp "$1.XXXXXX" 2>/dev/null) || return 1
  if ! printf '%s\n' "$2" > "$_tmp" 2>/dev/null || ! stride_state_commit "$_tmp" "$1"; then
    rm -f "$_tmp" 2>/dev/null
    return 1
  fi
  return 0
}

# (W3274) Defined up here, above the early step and heartbeat dispatches, so
# the agent-step path can time a subagent dispatch without parsing the rest.
# (W1455) Portable millisecond clock. GNU date supports %N (nanoseconds);
# BSD/macOS date prints a literal trailing 'N', so probe once and fall back
# to perl Time::HiRes (ships with macOS), then to whole-second granularity
# times 1000. STRIDE_HOOK_TIME_SOURCE forces the source for tests:
# ns|perl|seconds.
STRIDE_TIME_SOURCE_RESOLVED=""
resolve_time_source() {
  if [ -z "$STRIDE_TIME_SOURCE_RESOLVED" ]; then
    case "${STRIDE_HOOK_TIME_SOURCE:-}" in
      ns|perl|seconds) STRIDE_TIME_SOURCE_RESOLVED="${STRIDE_HOOK_TIME_SOURCE}" ;;
      *)
        if [[ "$(date +%s%N 2>/dev/null)" =~ ^[0-9]+$ ]]; then
          STRIDE_TIME_SOURCE_RESOLVED="ns"
        elif command -v perl >/dev/null 2>&1 && \
             [[ "$(perl -MTime::HiRes=time -e 'printf "%d", time()*1000' 2>/dev/null)" =~ ^[0-9]+$ ]]; then
          STRIDE_TIME_SOURCE_RESOLVED="perl"
        else
          STRIDE_TIME_SOURCE_RESOLVED="seconds"
        fi ;;
    esac
  fi
  printf '%s' "$STRIDE_TIME_SOURCE_RESOLVED"
}

# Current wall-clock time in integer milliseconds via the resolved source.
# Callers invoke this through $(now_ms), a subshell — so the cache only
# helps when the PARENT shell warmed it first (run_stride_section does)
# and the subshell inherits the resolved value.
now_ms() {
  resolve_time_source > /dev/null
  case "$STRIDE_TIME_SOURCE_RESOLVED" in
    ns)
      local _ns
      _ns=$(date +%s%N)
      printf '%s' $(( _ns / 1000000 ))
      ;;
    perl)
      perl -MTime::HiRes=time -e 'printf "%d", time()*1000'
      ;;
    *)
      printf '%s' $(( $(date +%s) * 1000 ))
      ;;
  esac
}

# (W3273) The workflow_steps names a skipped step event may carry: the steps the
# server accepts. after_doing and before_review are workflow_steps names too,
# but they are hook steps: the section runner reports them live as hook
# outcomes (W3280), so a skipped event for one would only contradict that.
STRIDE_STEP_EVENT_NAMES='["explorer","planner","implementation","reviewer"]'

# (W3273) The skipped events for completion payload file $1, as compact JSON
# objects joined by commas, or nothing: one per workflow_steps entry with
# dispatched false whose name is an accepted step, in payload order, at most
# 19 (with complete started a request holds at most 20). Keys in a fixed order:
# step, state, reason_code (only one of the six codes), reason (only a string,
# cut by word_cut at 200 code points, as the server counts; jq slices a string by
# code point whatever the locale; left out when no whole word fits). jq's escaping is the canon the PowerShell twin
# writes by hand. A payload that is not valid UTF-8 is outside the canon: jq
# replaces its bad bytes with U+FFFD, which the twin need not match.
stride_step_skipped_events() {
  [ -n "${1:-}" ] && [ -f "$1" ] || return 0
  [ "${HAS_JQ:-false}" = "true" ] || command -v jq > /dev/null 2>&1 || return 0
  jq -r --argjson names "$STRIDE_STEP_EVENT_NAMES" --argjson codes "$STRIDE_STEP_REASON_CODES" "$STRIDE_JQ_WORD_CUT"'
    if type == "object" and (.workflow_steps | type) == "array" then
      [ .workflow_steps[]
        | select(type == "object" and .dispatched == false and (.name | type) == "string")
        | select(.name as $n | ($names | index([$n])) != null)
        | {step: .name, state: "skipped"}
          + (if (.reason_code | type) == "string" and ((.reason_code as $c | $codes | index([$c])) != null)
             then {reason_code: .reason_code} else {} end)
          + (if (.reason | type) == "string"
             then (.reason | word_cut) as $r | (if $r == "" and .reason != "" then {} else {reason: $r} end)
             else {} end)
      ] | .[0:19] | map(tojson) | join(",")
    else empty end' "$1" 2>/dev/null
  return 0
}

# (W3273) Creates the sent marker for step $3 of task $1, claim $2, and fails
# when it already exists, so of two tool calls racing the same step only one
# sends it. noclobber opens with O_EXCL, so a planted symlink fails the create
# rather than being followed. The marker is made after every gate and before
# the post: a failed post is not retried, as reporting is best effort.
stride_step_mark() {
  local _dir="$PROJECT_DIR/.stride"
  stride_dir_make || return 1
  [ ! -L "$_dir/.step-sent.$1.$2.$3" ] && ( set -C; : > "$_dir/.step-sent.$1.$2.$3" ) 2>/dev/null
}

# (W3273) Posts one step event request: step $2 (claim or complete) for task $1,
# with events $3 (a list without brackets), in the background when $4 is bg and
# in the foreground otherwise, bounded by the same 2-second curl limit as the
# heartbeat. $5, optional, is the claim id the caller expects. Every gate the
# heartbeat has applies, and the task and claim ids come from the env cache: a
# task id that does not match it, a pair that a 409 stopped or a completion
# recorded, a missing auth file or an opt-out sends nothing. Never fails.
# (W3274) $6, optional, names the sent marker, the step by default; `-` makes
# none, for a dispatch that has no tool_use_id to tell it apart.
# (W3280) $7, optional, is `review`: a before_review outcome after a
# needs_review completion, which passes the completed-claim gate and whose 409
# leaves no stop notice (stride_step_gate).
stride_step_post() {
  local _want="$1" _step="$2" _events="$3" _mode="$4" _want_cid="${5:-}" _mark="${6:-$2}" _review="${7:-}"
  local _tid _cid _url _tok _body _notice=""
  stride_step_gate "$_want" "$_want_cid" "$_review" || return 0
  _tid=$STRIDE_GATE_TID
  _cid=$STRIDE_GATE_CID
  _url=$(stride_heartbeat_auth_url)
  _tok=$(stride_heartbeat_auth_token)
  [ -n "$_url" ] && [ -n "$_tok" ] || return 0
  [ -n "$_review" ] && _notice=nonotice
  if [ "$_mark" != "-" ]; then
    stride_step_mark "$_tid" "$_cid" "$_mark" || return 0
  fi
  # A step post names no agent (the heartbeat already does): it carries the
  # claim id, the events and the plugin version only.
  _body=$(stride_heartbeat_body "$_cid" "" "$(stride_plugin_version)" "$_events")
  if [ "$_mode" = "bg" ]; then
    # Every fd redirected, as for the heartbeat: a child holding the caller's
    # stdout would make the caller wait for the post after all.
    ( stride_heartbeat_send "$_tid" "$_cid" "$_body" "$_url" "$_tok" "$_step" "$_notice" ) < /dev/null > /dev/null 2>&1 &
  else
    # (W3280) The foreground posts of one hook run share one 2-second budget:
    # each may take the whole seconds left of it (at most 2), and once less
    # than one second is left the run posts no more steps. So a slow server
    # that still answers delays the hook by 2 seconds at most, as a server
    # that never answers does.
    STRIDE_POST_MAX_S=$(( (2000 - STRIDE_ACTIVITY_SPENT_MS) / 1000 ))
    [ "$STRIDE_POST_MAX_S" -gt 2 ] && STRIDE_POST_MAX_S=2
    stride_heartbeat_send "$_tid" "$_cid" "$_body" "$_url" "$_tok" "$_step" "$_notice" < /dev/null > /dev/null 2>&1
    STRIDE_POST_MAX_S=2
    STRIDE_ACTIVITY_SPENT_MS=$(( STRIDE_ACTIVITY_SPENT_MS + STRIDE_POST_MS ))
    [ $(( 2000 - STRIDE_ACTIVITY_SPENT_MS )) -lt 1000 ] && STRIDE_ACTIVITY_DOWN=1
  fi
  return 0
}

# (W3280) The gates every step post passes, in stride_step_post's order: a
# .stride.md, no env opt-out, no post earlier in this hook run that got no
# answer or used up the 2-second budget, an env cache with numeric task and claim ids that match $1 and $2 when
# given, a pair no 409 stopped and (unless $3 is `review`) no completion
# recorded, no file opt-out, and an auth file with a usable URL and token. On
# success it sets STRIDE_GATE_TID and STRIDE_GATE_CID and returns 0. The token
# is read only to see that one exists.
stride_step_gate() {
  local _want="$1" _want_cid="${2:-}" _review="${3:-}"
  local _dir="$PROJECT_DIR/.stride" _out _rest _tid="" _cid="" _seen _f _files
  STRIDE_GATE_TID=""
  STRIDE_GATE_CID=""
  [ -f "$STRIDE_MD" ] || return 1
  stride_dir_ok || return 1
  stride_live_reporting_env_off && return 1
  [ "${STRIDE_ACTIVITY_DOWN:-0}" = "1" ] && return 1
  [ -f "$ENV_CACHE" ] || return 1
  _out=$(stride_heartbeat_read_cache) || return 1
  _tid=${_out%%$'\n'*}
  _rest=${_out#*$'\n'}
  _cid=${_rest%%$'\n'*}
  case "$_tid" in '' | *[!0-9]*) return 1 ;; esac
  case "$_cid" in '' | *[!0-9]*) return 1 ;; esac
  [ "${#_tid}" -le 18 ] && [ "${#_cid}" -le 18 ] || return 1
  [ -z "$_want" ] || [ "$_want" = "$_tid" ] || return 1
  [ -z "$_want_cid" ] || [ "$_want_cid" = "$_cid" ] || return 1
  _files=".heartbeat-stopped .heartbeat-completed"
  [ -n "$_review" ] && _files=".heartbeat-stopped"
  for _f in $_files; do
    if [ -f "$_dir/$_f" ]; then
      _seen=""
      { IFS= read -r _seen < "$_dir/$_f"; } 2>/dev/null || :
      [ "$_seen" = "$_tid:$_cid" ] && return 1
    fi
  done
  stride_live_reporting_file_off && return 1
  [ -n "$(stride_heartbeat_auth_url)" ] || return 1
  [ -n "$(stride_heartbeat_auth_token)" ] || return 1
  STRIDE_GATE_TID=$_tid
  STRIDE_GATE_CID=$_cid
  return 0
}

# (W3273) After a successful claim: {step: claim, state: finished}, posted in
# the background. $1 is the task id and $2 the claim id this claim's own
# response proved; the env cache must already name the same pair. Sent markers
# left by any other task:claim pair are removed first, so at most two exist.
# (W3274) So are the dispatch stamps of any other pair: a subagent that failed
# never fires PostToolUse, and its stamp would otherwise stay.
stride_step_post_claim() {
  local _dir="$PROJECT_DIR/.stride" _m
  stride_dir_ok || return 0
  case "$1:$2" in *[!0-9:]* | :* | *:) return 0 ;; esac
  # (W3280) And the hook outcome attempt files of any other pair, so a new
  # claim counts its attempts from 1 again. (W3378) And its waiting records.
  for _m in "$_dir"/.step-sent.* "$_dir"/.agent-step.* "$_dir"/.hook-attempt.* "$_dir"/.user-wait* "$_dir"/.turn-wait.*; do
    [ -e "$_m" ] || [ -L "$_m" ] || continue
    case "$_m" in
      "$_dir/.step-sent.$1.$2."* | "$_dir/.agent-step.$1.$2."* | "$_dir/.hook-attempt.$1.$2."*) : ;;
      "$_dir/.user-wait.$1.$2."* | "$_dir/.user-wait-on.$1.$2" | "$_dir/.user-wait-lock.$1.$2" | "$_dir/.user-wait-refused.$1.$2" | "$_dir/.turn-wait.$1.$2."*) : ;;
      *) rm -f "$_m" 2>/dev/null ;;
    esac
  done
  stride_step_post "$1" claim '{"step":"claim","state":"finished"}' bg "$2"
}

# (W3273) Just before a completion goes out, once after_doing has passed:
# {step: complete, state: started} and the skipped events from payload file $2,
# in one request, in the foreground so it reaches the server while the claim is
# still held (a no-review task is Done once the call succeeds, and a post after
# it would be answered 409 claim_released). $1 is the numeric task id in the
# completion URL, or empty when the URL carries none.
stride_step_post_complete() {
  local _events='{"step":"complete","state":"started"}' _skipped
  # A completion URL with no numeric task id (an identifier or a variable)
  # cannot be matched to the cached claim, so it sends nothing.
  case "${1:-}" in '' | *[!0-9]*) return 0 ;; esac
  _skipped=$(stride_step_skipped_events "${2:-}")
  [ -n "$_skipped" ] && _events="$_events,$_skipped"
  stride_step_post "${1:-}" complete "$_events" fg
}

# --- (W3280) Hook outcomes ---------------------------------------------------
# While the claim is held, the after_doing section and (on a needs_review
# completion) the before_review section report what they did, one event per
# request: {step, state: started, attempt} before the first command,
# {state: finished, attempt, duration_ms} when every command passed, and
# {state: failed, attempt, duration_ms[, reason_code: timed_out],
# failed_command} on the command that failed or ran out of budget, posted before
# the hook returns its failure. Every post is in the foreground, and the
# foreground posts of one hook run share one 2-second budget: the first one
# that gets no answer, or that leaves less than a second of it, stops the rest
# for this hook run (STRIDE_ACTIVITY_DOWN). Never stdout, stderr or any output:
# the command line only, cut to at most 200 code points at a word boundary.
# Nothing here can change the hook's exit code, output or result JSON.

# A duration as the server takes it: a whole number from 0 to 2147483647.
stride_hook_outcome_ms() {
  local _v="${1:-0}"
  case "$_v" in '' | *[!0-9]*) _v=0 ;; esac
  _v=${_v#"${_v%%[!0]*}"}
  [ -n "$_v" ] || _v=0
  if [ "${#_v}" -gt 10 ] || [ "$_v" -gt 2147483647 ]; then
    _v=2147483647
  fi
  printf '%s' "$_v"
}

# One outcome event: step $1, state $2 (started, finished or failed), attempt
# $3, and for a finished or failed one the duration $4; a failed one also takes
# $5 (true when the budget ran out) and the command $6. Keys in a fixed order:
# step, state, attempt, duration_ms, reason_code, failed_command. The command
# reaches jq on stdin, never its argv, and jq cuts it and escapes it, the canon
# the PowerShell twin writes by hand. A command over 200 code points keeps its
# first 200 back to the end of the last whole word in them (a word being a
# run with no space, tab, CR or LF), so a token straddling the cut is dropped
# whole rather than sent in part, where the server's redaction could no longer
# recognise it; with no whole word left, failed_command is left out. Without
# jq the command is left out rather than escaped by hand, so a jq-less host
# sends a failed outcome with no failed_command.
stride_hook_outcome_event() {
  local _step="$1" _state="$2" _attempt="$3" _dur="${4:-0}" _timed="${5:-}" _cmd="${6-}" _ev _fc=""
  _ev="{\"step\":\"$_step\",\"state\":\"$_state\",\"attempt\":$_attempt"
  if [ "$_state" != "started" ]; then
    _ev="$_ev,\"duration_ms\":$(stride_hook_outcome_ms "$_dur")"
  fi
  if [ "$_state" = "failed" ]; then
    [ "$_timed" = "true" ] && _ev="$_ev,\"reason_code\":\"timed_out\""
    if [ -n "$_cmd" ] && { [ "${HAS_JQ:-false}" = "true" ] || command -v jq > /dev/null 2>&1; }; then
      _fc=$(printf '%s' "$_cmd" | jq -Rsc "$STRIDE_JQ_WORD_CUT word_cut" 2>/dev/null) || _fc=""
    fi
    [ "$_fc" = '""' ] && _fc=""
    [ -n "$_fc" ] && _ev="$_ev,\"failed_command\":$_fc"
  fi
  printf '%s}' "$_ev"
}

# The next attempt number for hook $3 of task $1, claim $2: the first n from 1
# whose .stride/.hook-attempt.<task>.<claim>.<hook>.<n> this call creates.
# A name that already exists in any form (a file, a link, even a dangling one,
# a FIFO) is skipped without being opened, and noclobber refuses to write over
# a regular file another run created between that check and the create, so two
# runs racing get different numbers. A name that cannot be created and does not
# exist means .stride/ is unusable: no number, so nothing is posted.
stride_hook_attempt_next() {
  local _dir="$PROJECT_DIR/.stride" _n=1 _f
  stride_dir_make || return 1
  while [ "$_n" -le 999 ]; do
    _f="$_dir/.hook-attempt.$1.$2.$3.$_n"
    if [ -e "$_f" ] || [ -L "$_f" ]; then
      _n=$((_n + 1))
      continue
    fi
    if ( set -C; : > "$_f" ) 2>/dev/null; then
      printf '%s' "$_n"
      return 0
    fi
    [ -e "$_f" ] || [ -L "$_f" ] || return 1
    _n=$((_n + 1))
  done
  return 1
}

# Before section $1's first command: decides whether this run reports, takes
# the attempt number and posts started. after_doing reports on the PreToolUse
# of a completion whose URL names the cached task, as complete started does;
# before_review on the PostToolUse of a completion that left the task held for
# review. Any other hook, route or task posts nothing.
stride_hook_outcome_start() {
  local _section="$1" _want="" _review="" _attempt
  STRIDE_OUTCOME_STEP=""
  STRIDE_OUTCOME_ATTEMPT=""
  STRIDE_OUTCOME_REVIEW=""
  [ "${HOOK_NAME:-}" = "$_section" ] || return 0
  [ "${STRIDE_ROUTE_ENDPOINT:-}" = "complete" ] || return 0
  case "${PHASE:-}:$_section" in
    pre:after_doing) _want="${STRIDE_ROUTE_TASK_ID:-}" ;;
    post:before_review) _want="${STRIDE_REVIEW_HELD_TID:-}"; _review=review ;;
    *) return 0 ;;
  esac
  case "$_want" in '' | *[!0-9]*) return 0 ;; esac
  stride_step_gate "$_want" "" "$_review" || return 0
  _attempt=$(stride_hook_attempt_next "$STRIDE_GATE_TID" "$STRIDE_GATE_CID" "$_section") || return 0
  STRIDE_OUTCOME_STEP=$_section
  STRIDE_OUTCOME_TID=$STRIDE_GATE_TID
  STRIDE_OUTCOME_CID=$STRIDE_GATE_CID
  STRIDE_OUTCOME_ATTEMPT=$_attempt
  STRIDE_OUTCOME_REVIEW=$_review
  stride_step_post "$STRIDE_OUTCOME_TID" "$_section" \
    "$(stride_hook_outcome_event "$_section" started "$_attempt")" fg "$STRIDE_OUTCOME_CID" - "$_review"
}

# After section $1 ended: finished with duration $2, or, given a third
# argument, failed with duration $2, the budget flag $3 and the command $4.
# Only the run stride_hook_outcome_start began reports, once.
stride_hook_outcome_end() {
  local _section="$1" _dur="$2" _state=finished _ev
  [ -n "$STRIDE_OUTCOME_ATTEMPT" ] && [ "$STRIDE_OUTCOME_STEP" = "$_section" ] || return 0
  if [ "$#" -ge 3 ]; then
    _state=failed
    _ev=$(stride_hook_outcome_event "$_section" failed "$STRIDE_OUTCOME_ATTEMPT" "$_dur" "$3" "${4-}")
  else
    _ev=$(stride_hook_outcome_event "$_section" finished "$STRIDE_OUTCOME_ATTEMPT" "$_dur")
  fi
  STRIDE_OUTCOME_STEP=""
  stride_step_post "$STRIDE_OUTCOME_TID" "$_section" "$_ev" fg "$STRIDE_OUTCOME_CID" - "$STRIDE_OUTCOME_REVIEW"
}

# --- (W3274) Explorer, planner and reviewer step events ----------------------
# hooks.json runs `agent-step` before and `agent-step-post` after every Agent
# tool call. While a task is claimed, a dispatch of stride:task-explorer, of the
# generic Plan subagent (the planner, stride-workflow Step 3) or of
# stride:task-reviewer posts {step, state: started} before it runs and
# {state: finished, duration_ms} after it returns. Any other subagent type, or
# a dispatch with no claimed task, posts nothing.
#
# This path and the waiting signal below are the only ones above the Bash path
# that read stdin. The Agent tool input carries the prompt and description,
# which can hold task text and tokens. jq reads stdin itself and prints only tool_input.subagent_type and the
# top-level tool_use_id, each checked against a charset inside jq; nothing else
# ever reaches a shell variable, a file or a request. tool_use_id is only a
# local file key: it is never sent. Without jq the path posts nothing.

# The step a subagent type reports, or failure (1) for any other type: exact,
# case-sensitive matches only.
stride_agent_step_name() {
  case "${1:-}" in
    stride:task-explorer) printf 'explorer' ;;
    Plan) printf 'planner' ;;
    stride:task-reviewer) printf 'reviewer' ;;
    *) return 1 ;;
  esac
}

# One agent step event: step $1, state $2 (started or finished), and $3, the
# duration in ms, only when given. Keys in a fixed order; the PowerShell twin
# writes the same bytes.
stride_agent_step_events() {
  local _ev="{\"step\":\"$1\",\"state\":\"$2\""
  [ -n "${3:-}" ] && _ev="$_ev,\"duration_ms\":$3"
  printf '%s}' "$_ev"
}

# Prints `<subagent_type>/<tool_use_id>` from the hook input on stdin, each
# empty unless it is a string in its charset. Reads stdin with jq only.
stride_agent_step_input() {
  [ "${HAS_JQ:-false}" = "true" ] || command -v jq > /dev/null 2>&1 || return 0
  jq -r '
    def ok($re): if type == "string" and test($re) then . else "" end;
    if type == "object" then
      ((if (.tool_input | type) == "object" then .tool_input.subagent_type else null end)
        | ok("^[A-Za-z0-9:_.-]{1,64}$"))
      + "/" + (.tool_use_id | ok("^[A-Za-z0-9_-]{1,64}$"))
    else empty end' 2>/dev/null | head -n 1
  return 0
}

# $1 is pre or post. Every cheap gate runs before stdin is read, so with no
# claimed task the hook input is never parsed and no stamp is written;
# stride_step_post then applies all of its own gates again. Never fails.
stride_agent_step_main() {
  local _mode="$1" _dir="$PROJECT_DIR/.stride" _out _rest _tid _cid _f _seen
  local _in _type _key _step _stamp _taken _start="" _now _dur="" _mark
  [ -f "$STRIDE_MD" ] || return 0
  stride_dir_ok || return 0
  stride_live_reporting_env_off && return 0
  [ -f "$ENV_CACHE" ] || return 0
  _out=$(stride_heartbeat_read_cache) || return 0
  _tid=${_out%%$'\n'*}
  _rest=${_out#*$'\n'}
  _cid=${_rest%%$'\n'*}
  case "$_tid" in '' | *[!0-9]*) return 0 ;; esac
  case "$_cid" in '' | *[!0-9]*) return 0 ;; esac
  [ "${#_tid}" -le 18 ] && [ "${#_cid}" -le 18 ] || return 0
  for _f in .heartbeat-stopped .heartbeat-completed; do
    if [ -f "$_dir/$_f" ]; then
      _seen=""
      { IFS= read -r _seen < "$_dir/$_f"; } 2>/dev/null || :
      [ "$_seen" = "$_tid:$_cid" ] && return 0
    fi
  done
  stride_live_reporting_file_off && return 0
  [ -t 0 ] && return 0
  _in=$(stride_agent_step_input)
  case "$_in" in */*) : ;; *) return 0 ;; esac
  _type=${_in%%/*}
  _key=${_in#*/}
  _step=$(stride_agent_step_name "$_type") || return 0
  [ -n "$_key" ] || _key=_
  _stamp="$_dir/.agent-step.$_tid.$_cid.$_step.$_key"
  if [ "$_mode" = "pre" ]; then
    # The start stamp, written before the post: the finished event's duration
    # is measured from it. Without a tool_use_id the last start wins and no
    # sent marker is made, as two such dispatches cannot be told apart.
    _now=$(now_ms)
    case "$_now" in '' | *[!0-9]*) : ;; *) stride_heartbeat_stamp "$_stamp" "$_now" || : ;; esac
    _mark="$_step-s-$_key"
    [ "$_key" = "_" ] && _mark="-"
    stride_step_post "$_tid" "$_step" "$(stride_agent_step_events "$_step" started)" bg "$_cid" "$_mark"
    return 0
  fi
  # Take the stamp with a rename, so of two racing posts only one reads it.
  _taken="$_stamp.taken.$$"
  if [ -f "$_stamp" ] && [ ! -L "$_stamp" ] && [ ! -e "$_taken" ] && [ ! -L "$_taken" ] \
     && mv -f "$_stamp" "$_taken" 2>/dev/null; then
    { IFS= read -r _start < "$_taken"; } 2>/dev/null || _start=""
    rm -f "$_taken" 2>/dev/null
  fi
  _start=${_start%$'\r'}
  case "$_start" in
    '' | *[!0-9]*) _start="" ;;
    *) [ "${#_start}" -le 15 ] || _start="" ;;
  esac
  if [ -n "$_start" ]; then
    _now=$(now_ms)
    case "$_now" in
      '' | *[!0-9]*) : ;;
      *)
        # The server takes 0..2147483647: a clock step back reads 0.
        _dur=$(( _now - 10#$_start ))
        [ "$_dur" -lt 0 ] && _dur=0
        [ "$_dur" -gt 2147483647 ] && _dur=2147483647
        ;;
    esac
  fi
  # No start stamp (a lost PreToolUse): finished with no duration, so the
  # step still shows as done rather than not reached.
  _mark="$_step-f-$_key"
  [ "$_key" = "_" ] && _mark="-"
  stride_step_post "$_tid" "$_step" "$(stride_agent_step_events "$_step" finished "$_dur")" bg "$_cid" "$_mark"
  return 0
}

# $1, optional, is the hook section running now. Only run_stride_section passes
# it, in-process; the `heartbeat` phases pass none, so an inherited HOOK_NAME
# can never name an activity.
stride_heartbeat_main() {
  local _dir="$PROJECT_DIR/.stride" _stamp _sstamp _now _out="" _rest _tid="" _cid="" _agent=""
  local _stopped="" _done="" _url _tok _body _key _activity="" _claimed=false
  [ -f "$STRIDE_MD" ] || return 0
  stride_live_reporting_env_off && return 0
  _stamp="$_dir/.heartbeat-last"
  _sstamp="$_dir/.session-signal-last"
  _now=$(date +%s 2>/dev/null)
  case "$_now" in
    '' | *[!0-9]*) return 0 ;;
  esac
  # Neither post is due: exit before reading anything else.
  stride_heartbeat_due "$_stamp" "$_now" || stride_heartbeat_due "$_sstamp" "$_now" || return 0

  if [ -f "$ENV_CACHE" ]; then
    _out=$(stride_heartbeat_read_cache) || _out=""
    _tid=${_out%%$'\n'*}
    _rest=${_out#*$'\n'}
    _cid=${_rest%%$'\n'*}
    _agent=${_rest#*$'\n'}
    _agent=${_agent%%$'\n'*}
  fi
  # (W3261) The no-claim rule: a claim is held only while the cache names a
  # numeric task:claim pair that no 409 stopped and no successful completion
  # recorded in .stride/.heartbeat-completed.
  case "$_tid:$_cid" in
    *[!0-9:]* | :* | *:) : ;;
    *)
      if [ "${#_tid}" -le 18 ] && [ "${#_cid}" -le 18 ]; then
        _claimed=true
        if [ -f "$_dir/.heartbeat-stopped" ]; then
          { IFS= read -r _stopped < "$_dir/.heartbeat-stopped"; } 2>/dev/null || :
          [ "$_stopped" = "$_tid:$_cid" ] && _claimed=false
        fi
        if [ -f "$_dir/.heartbeat-completed" ]; then
          { IFS= read -r _done < "$_dir/.heartbeat-completed"; } 2>/dev/null || :
          [ "$_done" = "$_tid:$_cid" ] && _claimed=false
        fi
      fi
      ;;
  esac

  if [ "$_claimed" = "true" ]; then
    stride_heartbeat_due "$_stamp" "$_now" || return 0
    stride_live_reporting_file_off && return 0
    _url=$(stride_heartbeat_auth_url)
    _tok=$(stride_heartbeat_auth_token)
    [ -n "$_url" ] && [ -n "$_tok" ] || return 0
    # Stamp BEFORE sending, and send nothing when the stamp cannot be written:
    # an unwritable .stride/ must not turn into a post on every tool call.
    stride_heartbeat_stamp "$_stamp" "$_now" || return 0
    _body=$(stride_heartbeat_body "$_cid" "$_agent" "$(stride_plugin_version)")
    # Every fd redirected: a child holding the caller's stdout would make Claude
    # Code (or a test's $(...)) wait for the post after all.
    ( stride_heartbeat_send "$_tid" "$_cid" "$_body" "$_url" "$_tok" ) < /dev/null > /dev/null 2>&1 &
    return 0
  fi

  # (W3261) No claim: the session signal, at most once a minute.
  stride_heartbeat_due "$_sstamp" "$_now" || return 0
  stride_live_reporting_file_off && return 0
  _url=$(stride_heartbeat_auth_url)
  _tok=$(stride_heartbeat_auth_token)
  [ -n "$_url" ] && [ -n "$_tok" ] || return 0
  _key=$(stride_session_key)
  [ -n "$_key" ] || return 0
  case "${1:-}" in
    after_review | after_goal) _activity="$1" ;;
  esac
  stride_heartbeat_stamp "$_sstamp" "$_now" || return 0
  _body=$(stride_session_signal_body "$_key" "$_agent" "$_activity" "$(stride_plugin_version)")
  ( stride_session_signal_send "$_body" "$_url" "$_tok" ) < /dev/null > /dev/null 2>&1 &
  return 0
}

# (W3189) hooks.json runs `heartbeat-post` on PostToolUse and `heartbeat` on
# PreToolUse: the phase never reads stdin, so its argument is the only way it
# can know which event fired, and only PostToolUse delivers a stop notice.
if [ "$PHASE" = "heartbeat-post" ] && [ "${BASH_SOURCE[0]:-$0}" = "$0" ]; then
  stride_heartbeat_deliver_notice
  stride_heartbeat_main
  exit 0
fi
if [ "$PHASE" = "heartbeat" ] && [ "${BASH_SOURCE[0]:-$0}" = "$0" ]; then
  stride_heartbeat_main
  exit 0
fi

# --- (W3331) Codex overrides for the explorer, planner and reviewer events ---
# The block above is stride's, byte for byte (Group 45 holds it). Codex differs
# in two ways, so these two functions replace stride's after it; bash uses the
# later definition. Neither reads anything but the agent type and tool_use_id.
#
# Codex spawns a subagent with its spawn_agent tool, and its hooks
# documentation says `spawn_agent` also matches `Agent`, so hooks.json runs
# `agent-step` and `agent-step-post` on PreToolUse and PostToolUse of that tool.
# A Codex custom agent is named by its `name` field, which in this plugin is
# task-explorer and task-reviewer (agents/); the stride:-prefixed names and the
# generic Plan subagent are mapped as well, for parity. Codex's planner is an
# inline outline, so a planner event goes out only if a Plan agent is spawned.
stride_agent_step_name() {
  case "${1:-}" in
    task-explorer | stride:task-explorer) printf 'explorer' ;;
    Plan) printf 'planner' ;;
    task-reviewer | stride:task-reviewer) printf 'reviewer' ;;
    *) return 1 ;;
  esac
}

# The documentation says a local function tool's tool_input holds its
# arguments, but it does not name the spawn_agent argument that holds the agent
# type. SubagentStart calls that field agent_type, so tool_input.agent_type is
# read, and tool_input.subagent_type when agent_type is not a string. jq reads
# stdin itself and prints only those and the top-level tool_use_id, each
# checked against its charset inside jq: the message, items or prompt never
# reach a shell variable, a file or a request. Without jq it prints nothing.
stride_agent_step_input() {
  command -v jq > /dev/null 2>&1 || return 0
  jq -r '
    def ok($re): if type == "string" and test($re) then . else "" end;
    if type == "object" then
      ((if (.tool_input | type) == "object" then
          (if (.tool_input.agent_type | type) == "string" then .tool_input.agent_type
           else .tool_input.subagent_type end)
        else null end)
        | ok("^[A-Za-z0-9:_.-]{1,64}$"))
      + "/" + (.tool_use_id | ok("^[A-Za-z0-9_-]{1,64}$"))
    else empty end' 2>/dev/null | head -n 1
  return 0
}

# Silent, exit 0, the post in the background: it can never block or fail the
# spawn it reports. No redirection on the call: bash would keep the caller's
# stdout open in a saved descriptor and the background post would inherit it.
if [ "$PHASE" = "agent-step" ] && [ "${BASH_SOURCE[0]:-$0}" = "$0" ]; then
  stride_agent_step_main pre
  exit 0
fi
if [ "$PHASE" = "agent-step-post" ] && [ "${BASH_SOURCE[0]:-$0}" = "$0" ]; then
  stride_agent_step_main post
  exit 0
fi

# --- (W3389) The waiting signal ----------------------------------------------
# A port of stride W3378. hooks.json runs `user-wait` when Codex is about to ask
# the user something (PermissionRequest, and PreToolUse for the question tool
# request_user_input) and `user-wait-end` on the events that mean the asking
# agent went on (docs/HOOK_RESEARCH.md, "What starts and ends a wait"). While a
# task is claimed the server is told {step: user_wait, state: started, kind}
# when the first prompt opens and {state: finished} when the last one is
# answered.
#
# A hook only changes small files under .stride/ and starts a background
# worker. T is the task id and C the claim id; every file is one line:
#   .user-wait.T.C.<agent>   permission or question: that agent has a prompt
#                            open. <agent> is main or sub-<agent_id>.
#   .user-wait-on.T.C        the kind the server was told; no file, no wait
#   .user-wait-lock.T.C      held by one worker for one compare and one post
#   .user-wait-refused.T.C   an older server refused: no more for this claim
# The worker compares the first two under the lock and posts the difference, so
# an end never goes out before its start, prompts opened together send one
# start, and a prompt opened during an end is put right by its own worker.
#
# Only the event name, whether the tool is request_user_input, the kind of model
# request and whose it is are taken from the hook input, inside jq. Without jq
# the path sends nothing. It never prints: output here could answer the prompt.
# stride_user_wait_read, _kind, _lock and _sync are stride's, byte for byte
# (Group 52 checks it).

# (W3407) A turn that ends while the task is claimed is a question too, whatever
# its text: only the user can start the agent again. hooks.json runs
# `user-wait-stop` on Stop, which does what `user-wait-end` does and then writes
#   .user-wait.T.C.turn      <epoch of the Stop> <the Stop gate's counter line>
# It counts as an open question once it is 15 seconds old, as long as the gate,
# which runs beside this hook, has refused nothing since and no subagent or
# command works.
# The main agent's next model request, Interrupt and SessionEnd delete it.
#
# Codex's Stop does not say what still works, so more files keep that:
#   .turn-wait.T.C.cmd-<tool_use_id>   a shell command that has not ended; see
#                                      stride_turn_command
#   .turn-wait.T.C.helper-<agent_id>   that subagent asked the model something
#                                      and has not stopped since
#   .turn-wait.T.C.free                when a subagent last stopped; the 15
#                                      seconds begin again then
#   .turn-wait.T.C.model               this Codex sends PreModelRequest. Without
#                                      that event nothing would end the wait, so
#                                      without this file none starts
# A subagent that stops after the turn did does not start the main agent again:
# Codex keeps its result for the next turn, so the wait is the user's.

# The first line of $1, or nothing when it is not a plain file.
stride_user_wait_read() {
  local _l=""
  if [ -f "$1" ] && [ ! -L "$1" ]; then
    { IFS= read -r _l < "$1"; } 2>/dev/null || :
  fi
  printf '%s' "${_l%$'\r'}"
}

# How long a turn must have ended before it counts as a wait, in seconds.
# STRIDE_TURN_WAIT_SECS can only shorten it, for tests.
stride_turn_wait_secs() {
  case "${STRIDE_TURN_WAIT_SECS:-}" in
    [1-9] | 1[0-5]) printf '%s' "$STRIDE_TURN_WAIT_SECS" ;;
    *) printf '15' ;;
  esac
}

# True when turn record $1 counts: it is old enough, the gate has refused nothing
# since, and no subagent or command of the claim works. The gate deletes its line when it
# permits, so no line is no refusal.
stride_turn_wait_counts() {
  local _l _at _gate _now _f
  _l=$(stride_user_wait_read "$1")
  case "$_l" in [1-9]*' '*) : ;; *) return 1 ;; esac
  _at=${_l%% *}
  case "$_at" in *[!0-9]*) return 1 ;; esac
  [ "${#_at}" -le 12 ] || return 1
  _now=$(date +%s 2>/dev/null)
  case "$_now" in '' | *[!0-9]*) return 1 ;; esac
  [ "$((_now - _at))" -ge "$(stride_turn_wait_secs)" ] || return 1
  _gate=$(stride_user_wait_read "$PROJECT_DIR/.stride/.stop-gate-blocks")
  [ -z "$_gate" ] || [ "$_gate" = "${_l#* }" ] || return 1
  _l=${1##*/.user-wait.}
  _at=$(stride_user_wait_read "$PROJECT_DIR/.stride/.turn-wait.${_l%turn}free")
  case "$_at" in
    '') : ;;
    [!1-9]* | *[!0-9]* | ?????????????*) return 1 ;;
    *) [ "$((_now - _at))" -ge "$(stride_turn_wait_secs)" ] || return 1 ;;
  esac
  _l="$PROJECT_DIR/.stride/.turn-wait.${_l%turn}"
  for _f in "$_l"helper-* "$_l"cmd-*; do
    if [ -e "$_f" ]; then return 1; fi
  done
  return 0
}

# What the open records under prefix $1 add up to: question when any agent asks
# one, else permission, or nothing when no prompt is open. A name with a dot
# after the prefix is a temp file still being written.
stride_user_wait_kind() {
  local _f _a _want=""
  for _f in "$1"*; do
    _a=${_f#"$1"}
    case "$_a" in
      *.*) continue ;;
      turn)
        if stride_turn_wait_counts "$_f"; then _want=question; fi
        continue
        ;;
      main | sub-*) : ;;
      *) continue ;;
    esac
    case "$(stride_user_wait_read "$_f")" in
      question) _want=question ;;
      permission) [ -n "$_want" ] || _want=permission ;;
    esac
  done
  printf '%s' "$_want"
}

# Takes lock file $1 with owner token $2, waiting up to 30 seconds. A holder
# makes one post of at most 2 seconds, so an owner unchanged for 5 is dead.
stride_user_wait_lock() {
  local _seen _prev="" _same=0 _i=0
  while [ "$_i" -lt 150 ]; do
    if [ ! -L "$1" ] && ( set -C; printf '%s\n' "$2" > "$1" ) 2>/dev/null; then return 0; fi
    _seen=$(stride_user_wait_read "$1")
    if [ "$_seen" = "$_prev" ]; then
      _same=$((_same + 1))
    else
      _prev=$_seen
      _same=0
    fi
    if [ "$_same" -ge 25 ]; then
      rm -f "$1" 2>/dev/null || return 1
      _same=0
    fi
    sleep 0.2
    _i=$((_i + 1))
  done
  return 1
}

# The worker, always in the background: task $1, claim $2, after $3 seconds.
stride_user_wait_sync() {
  local _d="$PROJECT_DIR/.stride" _me="$$.$RANDOM" _p _on _lock _refused _want _was _ev
  _p="$_d/.user-wait.$1.$2."
  _on="$_d/.user-wait-on.$1.$2"
  _lock="$_d/.user-wait-lock.$1.$2"
  _refused="$_d/.user-wait-refused.$1.$2"
  [ "$3" = "0" ] || sleep "$3"
  stride_user_wait_lock "$_lock" "$_me" || return 0
  _want=$(stride_user_wait_kind "$_p")
  _was=$(stride_user_wait_read "$_on")
  if [ "$_want" != "$_was" ] && [ ! -e "$_refused" ]; then
    _ev='{"step":"user_wait","state":"finished"}'
    [ -z "$_want" ] || _ev="{\"step\":\"user_wait\",\"state\":\"started\",\"kind\":\"$_want\"}"
    # A start is noted before it goes out: one that got no answer may still
    # have arrived, so its end must be sent too.
    if [ -z "$_want" ] || stride_heartbeat_stamp "$_on" "$_want"; then
      STRIDE_POST_CODE=""
      # In the foreground of this background worker: the lock covers the post.
      stride_step_post "$1" user_wait "$_ev" fg "$2" -
      case "$STRIDE_POST_CODE" in
        404 | 422)
          # A server that does not know the signal. The heartbeats go on.
          stride_heartbeat_stamp "$_refused" 1 || :
          rm -f "$_p"* "$_on" 2>/dev/null
          ;;
        # No answer: an end is tried again at the next ending event.
        '' | 000 | 429 | 5[0-9][0-9]) : ;;
        *) [ -n "$_want" ] || rm -f "$_on" 2>/dev/null ;;
      esac
    fi
  fi
  [ "$(stride_user_wait_read "$_lock")" = "$_me" ] && rm -f "$_lock" 2>/dev/null
  return 0
}

# Prints `<event>/<kind>/<agent>` from the hook input on stdin. <kind> is empty
# unless the event opens a prompt. <agent> is empty for an agent_id outside its
# charset, and for a model request that is not the waiting agent going on: a
# compaction, or one of Codex's own agents, such as the automatic reviewer,
# which carries no agent_id but whose thread is not the session's. \z, not $:
# jq's $ also matches before a trailing newline.
stride_user_wait_input() {
  command -v jq > /dev/null 2>&1 || return 0
  jq -r '
    def ok($re): if type == "string" and test($re) then . else "" end;
    if type == "object" then
      (.hook_event_name | ok("^[A-Za-z]{1,32}\\z")) as $ev
      | (if .agent_id == null then "main"
         else (.agent_id | ok("^[A-Za-z0-9_-]{1,64}\\z") | if . == "" then "" else "sub-" + . end) end) as $who
      | $ev
      + "/" + (if $ev == "PermissionRequest" then "permission"
               elif $ev == "PreToolUse" and .tool_name == "request_user_input" then "question"
               else "" end)
      + "/" + (if $ev != "PreModelRequest" then $who
               elif .kind != "sampling" then ""
               elif .agent_id != null then $who
               elif (.thread_id | type) == "string" and .thread_id == .session_id then "main"
               else "" end)
    else empty end' 2>/dev/null | head -n 1
  return 0
}

# A shell command that runs on in the background keeps the turn's wait back.
# Codex runs PreToolUse before a command and PostToolUse, with the same
# tool_use_id, only once it is seen to have ended: not when the call returns
# while the command runs, but at a later poll that finds it over. So the `pre`
# phase notes each command ($1 is start) and `post` forgets it ($1 is end); an
# id outside its charset counts as one unknown command. A command that was
# refused, could not start or ended unseen has no PostToolUse either and counts
# as running: Codex does not tell them apart.
#
# Two kinds are told by the command's own text. A patch applied through the shell
# is not noted: Codex reports its end as apply_patch, under another id. One with a
# line that ends in & leaves a program behind when it is over, so it is never
# forgotten. Never fails, prints nothing.
stride_turn_command() {
  local _d="$PROJECT_DIR/.stride" _id
  stride_dir_ok || return 0
  _id=$(printf '%s' "$INPUT" | jq -r '
    .tool_use_id | if type == "string" and test("^[A-Za-z0-9_-]{1,64}\\z") then . else "unknown" end' 2>/dev/null)
  if [ "$1" = "end" ]; then
    # The guard has switched file name patterns off.
    ( set +f; rm -f "$_d"/.turn-wait.*.cmd-"${_id:-unknown}" ) 2>/dev/null
  elif [[ ! "$COMMAND" =~ ^[[:space:]]*(cd[[:space:]][^\;\&\|]*\&\&[[:space:]]*)?apply_?patch[[:space:]] ]] && stride_step_gate ""; then
    [[ ! "$COMMAND" =~ [^\&]\&[[:space:]]*($'\n'|$) ]] || _id=left.running
    stride_heartbeat_stamp "$_d/.turn-wait.$STRIDE_GATE_TID.$STRIDE_GATE_CID.cmd-${_id:-unknown}" 1
  fi
  return 0
}

# $1 is start, end or stop, which is an end that can also start a turn's wait.
# Never fails.
stride_user_wait_main() {
  local _d="$PROJECT_DIR/.stride" _f _t _c _p _on _in _ev _kind _agent _h _gone="" _at="" _gate="" _wait=0
  if [ "$1" = "stop" ]; then
    # First of all: the gate runs beside this hook and may refuse at any moment.
    _gate=$(stride_user_wait_read "$_d/.stop-gate-blocks")
    _at=$(date +%s 2>/dev/null)
  fi
  if ! stride_step_gate ""; then
    # The claim ended or reporting is off: forget the wait, send nothing.
    [ "$1" != "start" ] && rm -f "$_d"/.user-wait.* "$_d"/.user-wait-on.* "$_d"/.turn-wait.* 2>/dev/null
    return 0
  fi
  _t=$STRIDE_GATE_TID
  _c=$STRIDE_GATE_CID
  _p="$_d/.user-wait.$_t.$_c."
  _on="$_d/.user-wait-on.$_t.$_c"
  _h="$_d/.turn-wait.$_t.$_c."
  [ "$1" = "start" ] && [ -e "$_d/.user-wait-refused.$_t.$_c" ] && return 0
  [ -t 0 ] && return 0
  _in=$(stride_user_wait_input)
  case "$_in" in */*/*) : ;; *) return 0 ;; esac
  _ev=${_in%%/*}; _in=${_in#*/}
  _kind=${_in%%/*}; _agent=${_in#*/}
  [ -n "$_agent" ] || return 0
  if [ "$1" = "start" ]; then
    [ -n "$_kind" ] || return 0
    stride_heartbeat_stamp "$_p$_agent" "$_kind" || return 0
    # A second later, so a prompt that is settled at once is not shown.
    ( stride_user_wait_sync "$_t" "$_c" 1 ) < /dev/null > /dev/null 2>&1 &
    return 0
  fi
  # Who works now, for the end of the main agent's turn.
  case "$_ev:$_agent" in
    PreModelRequest:main)
      [ -e "${_h}model" ] || stride_heartbeat_stamp "${_h}model" 1 || :
      ;;
    PreModelRequest:sub-*)
      _f="${_h}helper-${_agent#sub-}"
      [ -e "$_f" ] || stride_heartbeat_stamp "$_f" 1 || :
      ;;
    SubagentStop:sub-*)
      _f="${_h}helper-${_agent#sub-}"
      if [ -e "$_f" ]; then
        # The time first: once the helper file is gone, any worker may count.
        stride_heartbeat_stamp "${_h}free" "$(date +%s 2>/dev/null)" && rm -f "$_f" 2>/dev/null
        if [ -e "${_p}turn" ]; then _wait=$(stride_turn_wait_secs); fi
      fi
      ;;
  esac
  case "$_ev:$_agent" in
    PreModelRequest:main | Interrupt:main)
      [ -e "${_p}turn" ] && rm -f "${_p}turn" 2>/dev/null && _gone=1
      ;;
  esac
  case "$_ev:$_agent" in
    SessionEnd:*)
      for _f in "$_p"* "$_h"*; do
        [ -e "$_f" ] && rm -f "$_f" 2>/dev/null && _gone=1
      done
      ;;
    SubagentStop:main) return 0 ;;
    PreModelRequest:* | SubagentStop:* | Interrupt:* | Stop:*)
      [ -e "$_p$_agent" ] && rm -f "$_p$_agent" 2>/dev/null && _gone=1
      ;;
    *) return 0 ;;
  esac
  if [ "$1:$_ev:$_agent" = "stop:Stop:main" ] && [ -e "${_h}model" ] && [ ! -e "$_d/.user-wait-refused.$_t.$_c" ]; then
    # One that counts already is the same wait: it keeps its start.
    if ! stride_turn_wait_counts "${_p}turn" && stride_heartbeat_stamp "${_p}turn" "$_at $_gate"; then
      _wait=$(stride_turn_wait_secs)
    fi
  fi
  if [ "$_wait" -gt 0 ]; then
    # The hook is long gone when this one wakes.
    ( trap '' HUP; stride_user_wait_sync "$_t" "$_c" "$_wait" ) < /dev/null > /dev/null 2>&1 &
  fi
  # A record went away, or an earlier end got no answer.
  if [ -n "$_gone" ] || { [ -e "$_on" ] && [ -z "$(stride_user_wait_kind "$_p")" ]; }; then
    ( stride_user_wait_sync "$_t" "$_c" 0 ) < /dev/null > /dev/null 2>&1 &
  fi
  return 0
}

# Silent, exit 0, the post in the background, and no redirection on the call,
# all for the reasons given at the agent-step dispatch above.
if [ "$PHASE" = "user-wait" ] && [ "${BASH_SOURCE[0]:-$0}" = "$0" ]; then
  stride_user_wait_main start
  exit 0
fi
if [ "$PHASE" = "user-wait-end" ] && [ "${BASH_SOURCE[0]:-$0}" = "$0" ]; then
  stride_user_wait_main end
  exit 0
fi
if [ "$PHASE" = "user-wait-stop" ] && [ "${BASH_SOURCE[0]:-$0}" = "$0" ]; then
  stride_user_wait_main stop
  exit 0
fi

# --- (W3282) Codex hook outcomes ---------------------------------------------
# A port of stride W3280. stride's hook script runs the .stride.md sections, so
# it can time them itself; Codex's agent runs those commands (property 3
# above), so here the skills call this phase around a section instead:
#
#   stride-hook.sh hook-outcome <after_doing|before_review> started
#   stride-hook.sh hook-outcome <after_doing|before_review> finished
#   stride-hook.sh hook-outcome <after_doing|before_review> failed <n> [timed-out]
#
# No argument carries free text. The attempt number, the duration and the
# failing command come from this script: <n> is the number of the command that
# failed, counting the section's commands from 1, and the line is read from
# .stride.md, so no command output can reach a request. The duration is the
# time from the started call to this one. Both sections run while the claim is
# still held (Codex runs before_review before the completion call), so no
# post needs the completed-claim exemption. Silent, always exit 0, never stdin.
# The gates, the body, the 2-second budget shared by one hook run's posts and
# the 409 handling are the step events' own.

# Copied from stride: true when the logical line ends in a backslash that
# escapes the newline.
line_continues() {
  # NOTE: _len must be declared in a SEPARATE local statement — the words
  # of a single `local a=$1 b=${#a}` command are expanded before any
  # assignment lands, so ${#_line} would read the (unset) outer variable
  # and abort under `set -u`.
  local _line="$1"
  local _i=0 _len=${#_line} _state="none" _c
  while [ "$_i" -lt "$_len" ]; do
    _c="${_line:_i:1}"
    if [ "$_state" = "single" ]; then
      [ "$_c" = "'" ] && _state="none"
      _i=$((_i + 1))
    elif [ "$_c" = "\\" ]; then
      # Backslash escapes the next char; with no next char it escapes the
      # newline — that IS the continuation marker.
      [ $((_i + 1)) -eq "$_len" ] && return 0
      _i=$((_i + 2))
    elif [ "$_state" = "double" ]; then
      [ "$_c" = '"' ] && _state="none"
      _i=$((_i + 1))
    else
      case "$_c" in
        "'") _state="single" ;;
        '"') _state="double" ;;
      esac
      _i=$((_i + 1))
    fi
  done
  return 1
}

# Command number $2 (from 1) of .stride.md section $1, as written, leading
# space removed; continuation lines are joined, comments and blanks are not
# counted. The reading rules are stride's run_stride_section. Prints nothing
# when there is no such command.
stride_hook_section_command() {
  local _section="$1" _want="$2" _found=0 _capture=0 _pending="" _n=0 _line _cmd _trimmed
  [ -f "$STRIDE_MD" ] || return 0
  while IFS= read -r _line || [ -n "$_line" ]; do
    case "$_line" in
      "## "*)
        [ "$_found" -eq 1 ] && break
        _cmd="${_line#\#\# }"
        _cmd="${_cmd%"${_cmd##*[![:space:]]}"}"
        [ "$_cmd" = "$_section" ] && _found=1
        continue
        ;;
    esac
    [ "$_found" -eq 1 ] || continue
    case "$_line" in
      '```bash'*) _capture=1; continue ;;
      '```'*) [ "$_capture" -eq 1 ] && break; continue ;;
    esac
    [ "$_capture" -eq 1 ] || continue
    _cmd="${_line%$'\r'}"
    if [ -n "$_pending" ]; then
      _cmd="${_pending}${_cmd}"
      _pending=""
    else
      case "${_cmd#"${_cmd%%[![:space:]]*}"}" in \#*) continue ;; esac
    fi
    if line_continues "$_cmd"; then
      _pending="${_cmd%\\}"
      continue
    fi
    _trimmed="${_cmd#"${_cmd%%[![:space:]]*}"}"
    [ -z "$_trimmed" ] && continue
    case "$_trimmed" in \#*) continue ;; esac
    _n=$((_n + 1))
    [ "$_n" -eq "$_want" ] && { printf '%s' "$_trimmed"; return 0; }
  done < "$STRIDE_MD"
  # A trailing backslash on the section's last line.
  _trimmed="${_pending#"${_pending%%[![:space:]]*}"}"
  case "$_trimmed" in '' | \#*) return 0 ;; esac
  [ $((_n + 1)) -eq "$_want" ] && printf '%s' "$_trimmed"
  return 0
}

# $1 section, $2 state, $3 command number (failed), $4 `timed-out` (failed).
# A run is recorded in .stride/.hook-attempt.<task>.<claim>.<section>.run as
# "<attempt> <start ms> <ms spent posting> <server down>", so the next claim
# removes it with the attempt files, and so a server that did not answer the
# started post is not waited for a second time.
stride_hook_codex_outcome() {
  local _section="$1" _state="$2" _number="${3:-}" _timed="" _cmd=""
  local _dir="$PROJECT_DIR/.stride" _tid _cid _run _taken _attempt="" _start="" _spent="" _down="" _now
  case "$_section" in after_doing | before_review) : ;; *) return 0 ;; esac
  case "$_state" in started | finished | failed) : ;; *) return 0 ;; esac
  stride_step_gate "" || return 0
  _tid=$STRIDE_GATE_TID
  _cid=$STRIDE_GATE_CID
  _run="$_dir/.hook-attempt.$_tid.$_cid.$_section.run"

  if [ "$_state" = "started" ]; then
    _attempt=$(stride_hook_attempt_next "$_tid" "$_cid" "$_section") || return 0
    stride_step_post "$_tid" "$_section" \
      "$(stride_hook_outcome_event "$_section" started "$_attempt")" fg "$_cid" -
    # The clock starts after the post, so the post is not part of the hook.
    _now=$(now_ms)
    _taken=$(umask 077 && mktemp "$_dir/.hook-run.XXXXXX" 2>/dev/null) || return 0
    printf '%s %s %s %s\n' "$_attempt" "$_now" "${STRIDE_ACTIVITY_SPENT_MS:-0}" \
      "${STRIDE_ACTIVITY_DOWN:-0}" > "$_taken" 2>/dev/null
    stride_state_commit "$_taken" "$_run"
    return 0
  fi

  _now=$(now_ms)
  # Taken by rename, so two end calls never both report one run.
  _taken="$_run.$$"
  [ -f "$_run" ] && [ ! -L "$_run" ] && [ ! -e "$_taken" ] && [ ! -L "$_taken" ] || return 0
  mv "$_run" "$_taken" 2>/dev/null || return 0
  { read -r _attempt _start _spent _down < "$_taken"; } 2>/dev/null || :
  rm -f "$_taken" 2>/dev/null
  case "$_attempt" in '' | *[!0-9]*) return 0 ;; esac
  case "$_start" in '' | *[!0-9]*) return 0 ;; esac
  case "$_spent" in '' | *[!0-9]*) _spent=0 ;; esac
  [ "${#_attempt}" -le 3 ] && [ "${#_start}" -le 15 ] && [ "${#_spent}" -le 6 ] || return 0
  [ "$_down" = "1" ] && return 0
  STRIDE_ACTIVITY_SPENT_MS=$_spent
  _now=$(( _now - _start ))
  [ "$_now" -ge 0 ] || _now=0

  if [ "$_state" = "finished" ]; then
    stride_step_post "$_tid" "$_section" \
      "$(stride_hook_outcome_event "$_section" finished "$_attempt" "$_now")" fg "$_cid" -
    return 0
  fi
  case "$_number" in
    '' | *[!0-9]*) : ;;
    *) [ "${#_number}" -le 4 ] && _cmd=$(stride_hook_section_command "$_section" "$((10#$_number))") ;;
  esac
  [ "${4:-}" = "timed-out" ] && _timed=true
  stride_step_post "$_tid" "$_section" \
    "$(stride_hook_outcome_event "$_section" failed "$_attempt" "$_now" "$_timed" "$_cmd")" fg "$_cid" -
  return 0
}

if [ "$PHASE" = "hook-outcome" ] && [ "${BASH_SOURCE[0]:-$0}" = "$0" ]; then
  stride_hook_codex_outcome "${2:-}" "${3:-}" "${4:-}" "${5:-}" < /dev/null > /dev/null 2>&1
  exit 0
fi

INPUT=$(cat)
[ -n "$INPUT" ] || exit 0

# jq is required for every path below: the payload discriminator needs real
# JSON types, and a pure-bash fallback cannot tell the boolean `true` from the
# string "true" — the exact confusion loop_state_payload_ok exists to prevent.
# Absent jq we record nothing, which is the safe direction.
command -v jq > /dev/null 2>&1 || exit 0

# --- Where the record lives ----------------------------------------------
# >>> project root (D410) -- byte-identical in stride-hook.sh and stride-stop-gate.sh
# The skills find the root as CODEX_PROJECT_DIR, then CLAUDE_PROJECT_DIR, then
# the nearest directory at or above the working directory holding .stride.md
# (D404). The hooks use the SAME order, walking up from the event's own `.cwd`
# (Codex puts the workspace on the event; the hook's own cwd is not promised)
# or, with no `.cwd`, from $PWD. Without that walk a nested repo or a
# subdirectory put the loop-state and claim records in a .stride/ the skills
# never read, and the Stop gate judged the wrong record.
# - The walk stops at the NEAREST .stride.md, so the .stride_auth.md read from
#   this root is never a parent project's.
# - A relative `.cwd` is walked from $PWD, and the loop stops at "/" or when
#   dirname stops shrinking, so it always ends. `/` is never searched for a
#   .stride.md, though a `.cwd` spelled `//` is, and a `.cwd` of `/` with
#   nothing found falls back to `/`.
# - The found root is canonicalised with CDPATH cleared, so a CDPATH entry can
#   never print a second path into the capture (every root block in the
#   skills does the same, W2688).
# - NO .stride.md anywhere above: the root is the event's `.cwd`, then ".",
#   exactly as before D410. Unlike the skills, which then have no root and do
#   nothing, the recorder must still write its record, and this never reaches
#   ABOVE the event's cwd.
# Reading `.cwd` from the host's own event document is not widening a path
# from an API response body: `.cwd` is supplied by Codex, not the Stride
# server. The type check keeps {"cwd": 5} from becoming the root "5".
PROJECT_DIR="${CODEX_PROJECT_DIR:-${CLAUDE_PROJECT_DIR:-}}"
if [ -z "$PROJECT_DIR" ]; then
  _event_cwd=$(printf '%s' "$INPUT" \
    | jq -r 'try (if (.cwd | type) == "string" then .cwd else empty end) catch empty' 2>/dev/null || printf '')
  _walk="${_event_cwd:-$PWD}"
  case "$_walk" in /*) ;; *) _walk="$PWD/$_walk" ;; esac
  # Fold `..` and `.` the way the shell's own $PWD is folded, so a lexical
  # dirname never visits a directory BELOW the cwd (/a/p/x/.. would otherwise
  # check /a/p/x). An absent directory keeps the lexical value, so a `..`
  # across one can still walk below the start.
  _norm=$(CDPATH= cd -- "$_walk" 2>/dev/null && pwd -L) && [ -n "$_norm" ] && _walk=$_norm
  while [ -n "$_walk" ] && [ "$_walk" != "/" ]; do
    if [ -f "$_walk/.stride.md" ]; then
      PROJECT_DIR=$(CDPATH= cd -- "$_walk" 2>/dev/null && pwd -P) || PROJECT_DIR=""
      [ -n "$PROJECT_DIR" ] || PROJECT_DIR="$_walk"
      break
    fi
    _up=$(dirname -- "$_walk")
    [ "$_up" != "$_walk" ] || break
    _walk=$_up
  done
  [ -n "$PROJECT_DIR" ] || PROJECT_DIR="$_event_cwd"
fi
[ -n "$PROJECT_DIR" ] || PROJECT_DIR="."
# <<< project root (D410)

# (W3262) The heartbeat's claim record, named as the heartbeat block names it,
# so record_completed_claim and stride_heartbeat_read_cache work on this path.
# (D601) A .stride that is a link is never read either: below a file, no path exists.
ENV_CACHE="$PROJECT_DIR/.stride/.heartbeat-claim"
stride_dir_ok || ENV_CACHE=/dev/null/.stride/.heartbeat-claim
# (W3331) The step functions gate on it, as the heartbeat phases do.
STRIDE_MD="$PROJECT_DIR/.stride.md"

# The loop-state record. Path is identical across every port — Claude Code
# (W2123), Gemini (W2144), Copilot (W2147) and this one must interoperate on
# one path, because a checkout may be driven by more than one of them.
LOOP_STATE_FILE="$PROJECT_DIR/.stride/.loop-state.json"

# W2181. The claim pointer the Stop gate's held-claim condition reads: which
# task this session claimed and has not completed. Written by the claim arm,
# cleared by that same arm on every claim and by a RECORDED completion. This
# port has no `.stride-env-cache` (see the omitted list above), so this is its
# own source for that question rather than a ported one.
CLAIM_STATE_FILE="$PROJECT_DIR/.stride/.claim-state.json"

# (W3262, a port of stride W3261) Writes the SHA-256 hex of this session's id
# to .stride/.session-key, so the heartbeat path (which never reads stdin) can
# send the session signal. Codex gives every command hook `session_id` on its
# stdin (for a subagent's hooks, the parent's id) and no environment variable,
# so this stdin path is where the key comes from. Only .session_id is read out
# of $INPUT, which also carries the tool input and so possibly a token;
# agent_id is never read, so a subagent's tool call keeps its parent's key and
# never becomes a session of its own. Only the hash is stored. Best-effort and
# silent: nothing reaches stdout (property 1).
write_session_key() {
  local _sid="" _key _file="$PROJECT_DIR/.stride/.session-key" _old=""
  # Only a Stride project: the heartbeat path needs .stride.md anyway, and a
  # shell call in any other repository must not leave a .stride/ behind.
  [ -f "$PROJECT_DIR/.stride.md" ] || return 0
  stride_dir_ok || return 0
  _sid=$(printf '%s' "$INPUT" | jq -r '.session_id // empty' 2>/dev/null || echo "")
  [ -n "$_sid" ] || _sid="${CODEX_SESSION_ID:-}"
  [ -n "$_sid" ] || _sid="${CLAUDE_SESSION_ID:-}"
  stride_session_id_ok "$_sid" || return 0
  _key=$(stride_sha256_text "$_sid")
  [ "${#_key}" -eq 64 ] || return 0
  if [ -f "$_file" ] && [ ! -L "$_file" ]; then
    { IFS= read -r _old < "$_file"; } 2>/dev/null || :
    [ "$_old" = "$_key" ] && return 0
  fi
  printf '%s\n' "$_key" | stride_state_write "$_file"
  return 0
}

# --- Read the shell command off this call's input ------------------------
# Candidates are ENUMERATED, never a recursive `..` scan. A wildcard scan
# would sweep the Bearer token out of `.tool_input.command` into whatever
# else it matched. Codex's `shell` tool takes argv-style arguments, so the
# array form is tried alongside the string form.
COMMAND=$(printf '%s' "$INPUT" | jq -r '
  ( .tool_input.command // empty | if type == "array" then join(" ") else . end )
  // ( .tool_input.cmd // empty | if type == "array" then join(" ") else . end )
  // ( .command // empty | if type == "array" then join(" ") else . end )
  // ( .arguments.command // empty | if type == "array" then join(" ") else . end )
  // ( .input.command // empty | if type == "array" then join(" ") else . end )
  // ""
' 2>/dev/null || echo "")

[ -n "$COMMAND" ] || exit 0

# (W3262) Before either phase's guard, so both pre and post refresh the key.
write_session_key
[ "$PHASE" = "pre" ] && stride_agent_links_clear
case "$PHASE" in
  pre) stride_turn_command start ;;
  post) stride_turn_command end ;;
esac

# =========================================================================
# The `pre` phase — the stdout-preservation guard (W2181)
# =========================================================================
#
# WHY THIS PORT NEEDS IT, in this port's own terms. The recorder below reads
# a completion's response body off the Bash tool's STDOUT, on the PostToolUse
# event. Nothing else in this port ever sees that body. So a command that
# takes the response off stdout — into a file, into a transformer — leaves the
# recorder with nothing to read: `.stride/.loop-state.json` is never written,
# and the Stop gate that reads it then permits an early stop with the task
# still sitting in Doing. No error is raised anywhere along that path, which
# is what makes it worth a hook: the failure is SILENT, and the operator's
# first sign of it is work that quietly never left the board.
#
# The refusal is therefore not a policy preference about shell style. It is
# the only point in this port where that silence can be turned into a message.
#
# SCOPE — read this before widening the prefilter. The guard fires ONLY on the
# three endpoints the recorder actually routes: /api/tasks/claim, .../complete
# and .../mark_reviewed. It deliberately does NOT fire on every /api/tasks/
# call, because this port's own documented agent shell hides stdout on two
# other endpoints on purpose — the changed_files upload and the after_goal
# status probe (see skills/stride-completing-tasks/SKILL.md). Those responses
# feed no recorder here, so hiding them costs nothing, and refusing them would
# be a false positive against instructions this repository itself ships. In
# the Claude Code original those calls are made by the hook rather than by the
# agent, so its PreToolUse never sees them and the question never arises. This
# is the one place where behaviour parity required a DIFFERENT scope, not the
# same one.
#
# CROSS-PORT AGREEMENT, and the ONE place this port deliberately differs
# (recorded by W2184, which drove all three hardened guards over one corpus).
# On every other shape the three agree. Refused in all three: -O,
# --remote-name, --remote-name-all, any pipe whose next stage is not `tee`, and
# -o/-oX/-sSo/--output/--output= or > >> 1> >| &> >&2 **to a target that port
# does not read** -- which, here and in stride-gemini, means any target at all.
# Permitted in all three: a bare call, `tee`, every stderr-only redirect
# (2> 2>> 2>&1 2>&2), a `>` or `-o` inside a quoted payload, and -- BELOW each
# port's scan ceiling -- an endpoint appearing only inside a redirect target.
#
# That last one is the only entry here that depends on the ceiling, and it is
# qualified rather than dropped because the dependence is uniform. Above the
# ceiling no port has a blanked operator view to walk, so all three judge scope
# on the raw text whole and all three therefore REFUSE the shape. Agreement
# holds on both sides of the ceiling; what changes is the verdict, not which
# ports share it. Any future port that blanks redirect targets above its own
# ceiling would be the divergence, and would owe an entry below.
#
# The target qualifier in that first list is load-bearing, and an earlier
# revision of this comment omitted it and so contradicted the paragraph below.
#
# THE DIVERGENCE: stride-copilot PERMITS `-o`/`--output`/`>` when the target is
# its canonical response file, and permits a transformer or redirect after a
# `tee` into it, because that port resolves a response FILE-FIRST and genuinely
# reads the file back. This port refuses those shapes for ANY target, because it
# reads the response off stdout alone -- and more than that, it is built to
# REFUSE reading `.stride/.last-api-response.json` at all (see
# own_call_response_payload below: that cache is live here, and a cross-call read
# would record a completion that never happened). So the same command is safe
# there and unsafe here, and the two verdicts are both correct.
#
# The mirror of that: `tee -a <that file>` is refused in stride-copilot, because
# appending corrupts the single JSON document its Tier 1 parses, and permitted
# here, because `tee -a` still passes the body through on stdout, which is all
# this port reads. Do not "fix" either direction into agreement.
#
# The command text carries a Bearer token in every case the guard matches, so
# NOTHING derived from it may reach a message, a log or a file. All four
# messages below are literals selected by a `case`; none interpolates.

# Above this many BYTES the scan goes stateless: quote blanking is skipped and
# the raw text is judged as-is. That direction is deliberate — raw text is a
# superset of what blanking would have left, so the pathological case
# over-refuses and never over-permits.
#
# 100,000, not 4,000. The ceiling originally echoed the canonical plugin's
# figure, on the reasoning that tracking quote state across a long document
# costs more than the guard is worth. That reasoning does not survive contact
# with THIS port's traffic: a Stride completion is a single call carrying
# completion_summary and completion_notes, so a perfectly ordinary one runs to
# several KB — and above the ceiling the prose inside that payload is read as
# live shell syntax, which refused the operator's own well-formed completion
# call. A guard that blocks the correct command is worse than no guard, because
# the operator's only way past it is to stop using the tool.
#
# The actual cost is one linear awk pass, which is nothing at this size, so the
# ceiling exists only to bound the pathological input rather than to buy
# anything on the normal path. A command over 100 KB is not a completion call.
CODEX_GUARD_MAX_SCAN=100000

# The command word of a pipeline stage: the first word that is not a leading
# `env`-style assignment. `tee` reached this way is the blessed pipe; the same
# name appearing as an ARGUMENT ("curl ... -d @tee.json") is not a stage and
# never reaches here.
# W2184 added the compound-keyword skips. The cross-port matrix found that
# `RESP=$(curl ... -o x)`, a backtick substitution, `( curl ... > f )`,
# `{ curl ... -o f; }` and `if`/`while`-guarded calls were all PERMITTED here
# while the sibling ports refused them: each puts something other than curl in
# command position, so the whole segment was skipped -- the redirect rule with
# it. The caller additionally neutralises the grouping characters.
codex_guard_cmd_word() {
  local _cg_stage="$1" _cg_word
  for _cg_word in $_cg_stage; do
    case "$_cg_word" in
      '') continue ;;
      *=*) continue ;;
      env|command|builtin|exec|nohup|time) continue ;;
      if|then|elif|else|fi|while|until|do|done|'!') continue ;;
      *) printf '%s' "${_cg_word##*/}"; return 0 ;;
    esac
  done
  return 0
}

# Replace every single- and double-quoted run with spaces of the same length.
# Blanking rather than deleting keeps every offset stable, so an operator
# found afterwards is genuinely an operator and not a character that was
# sitting inside a quoted payload. This is what keeps a JSON body containing
# `>` from reading as a redirect.
# QUOTE STATE CARRIES ACROSS NEWLINES, and that is the whole reason this is
# written as one buffered pass rather than the obvious per-line awk action.
# Per-line blanking resets the quote state at every record boundary, so a
# payload spanning lines —
#
#     curl ... -d '{
#       "completion_notes": "..."
#     }' > resp.json
#
# — left the newlines INSIDE the quoted run unblanked. The splitter then treated
# them as command separators, the redirect landed in a segment carrying no
# endpoint, and the call was silently permitted. A newline inside quotes is
# payload, not a separator, and only a whole-buffer pass can know that.
#
# BACKSLASH ESCAPES are honoured too, with the shell's own asymmetry: inside
# DOUBLE quotes a backslash escapes the next character, so `\"` does NOT close
# the run; inside SINGLE quotes a backslash is a literal and closes nothing.
# Getting that wrong desynchronises the state on an ordinary escaped JSON body
# (`-d "{\"a\":\"b>c\"}"`) and exposes payload characters as operators.
#
# Every consumed character contributes exactly one output character, so the
# result is LENGTH-PRESERVING — which is what lets the caller cut the raw and
# blanked views at the same offsets. Do not "simplify" this by deleting runs.
codex_guard_blank_quotes() {
  printf '%s' "$1" | awk '
    { buf = (NR == 1 ? $0 : buf "\n" $0) }
    END {
      out = ""; q = ""
      n = length(buf)
      i = 1
      while (i <= n) {
        c = substr(buf, i, 1)
        if (q == "") {
          if (c == "\\") {
            # Escaped character outside quotes: neutralise BOTH bytes, so an
            # escaped redirect (`\>`) is not read as an operator.
            out = out " "
            if (i + 1 <= n) { out = out " "; i += 2 } else { i += 1 }
            continue
          }
          if (c == "\"" || c == "'"'"'") { q = c; out = out " "; i += 1; continue }
          out = out c; i += 1; continue
        }
        if (q == "\"" && c == "\\") {
          out = out " "
          if (i + 1 <= n) { out = out " "; i += 2 } else { i += 1 }
          continue
        }
        if (c == q) { q = ""; out = out " "; i += 1; continue }
        # Inside a quoted run everything is payload, newlines included.
        out = out " "; i += 1
      }
      printf "%s", out
    }
  ' 2>/dev/null || printf '%s' "$1"
}

# Cut both views into segments at ONE set of offsets, and emit them paired.
#
# The boundaries are located in the blanked view so that a separator inside a
# quoted payload does not split a command; the same offsets then cut the raw
# view, which is only sound because blanking is length-preserving (the caller
# asserts that). Each record is `<raw>\037<blanked>\036`.
#
# The two strings are passed through the ENVIRONMENT rather than `awk -v`,
# which processes backslash escapes in its value — a command containing `\n` or
# `\t` would otherwise arrive at awk transformed, and the offsets would no
# longer line up with what bash measured.
codex_guard_split_pairs() {
  CG_SP_RAW="$1" CG_SP_BL="$2" awk '
    function emit(s, e,   r, b) {
      if (e < s) return
      r = substr(raw, s, e - s + 1)
      b = substr(bl,  s, e - s + 1)
      printf "%s\037%s\036", r, b
    }
    BEGIN {
      raw = ENVIRON["CG_SP_RAW"]
      bl  = ENVIRON["CG_SP_BL"]
      n = length(bl); start = 1; i = 1
      while (i <= n) {
        c  = substr(bl, i, 1)
        c2 = substr(bl, i, 2)
        if (c2 == "&&" || c2 == "||") { emit(start, i - 1); i += 2; start = i; continue }
        if (c == ";" || c == "\n")    { emit(start, i - 1); i += 1; start = i; continue }
        i++
      }
      emit(start, n)
    }
  ' 2>/dev/null
}

# Raw text with every REDIRECT TARGET blanked, for the scope test only.
#
# W2184 added this. Without it `curl https://example.test/x > /tmp/api/tasks/9/complete`
# is refused: the segment carries curl and a redirect, and a routed endpoint
# appears -- but only inside the redirect's own target, which says nothing about
# what was called. A sibling port permitted it, so the two disagreed. The
# endpoint has to appear somewhere a request could actually go.
#
# Target spans are located in the BLANKED view and blanked in the RAW view at the
# same offsets, which stays sound because every substitution is a space per byte.
codex_guard_scope_text() {
  CODEX_SC_RAW="$1" CODEX_SC_BL="$2" LC_ALL=C awk '
    BEGIN {
      raw = ENVIRON["CODEX_SC_RAW"]; bl = ENVIRON["CODEX_SC_BL"]
      n = length(bl); out = raw; i = 1
      while (i <= n) {
        if (substr(bl, i, 1) != ">") { i++; continue }
        j = i + 1
        while (j <= n && (substr(bl, j, 1) == ">" || substr(bl, j, 1) == "|" || substr(bl, j, 1) == "&")) j++
        while (j <= n && substr(bl, j, 1) ~ /[ \t]/) j++
        while (j <= n && substr(bl, j, 1) !~ /[ \t\n;|&]/) {
          out = substr(out, 1, j - 1) " " substr(out, j + 1)
          j++
        }
        i = j
      }
      printf "%s", out
    }
  ' 2>/dev/null || printf '%s' "$1"
}

# A `>` the shell never reads as an operator, neutralised so no rule reads it as
# one either. `--data-urlencode n=a\>` carries a BACKSLASH-ESCAPED `>`: the shell
# passes it to curl as a literal character and redirects nothing. Both walks over
# the operator view used to take it for syntax, and the two failures point in
# opposite directions:
#
#   * the scope pass blanks the word AFTER a redirect operator, so an escaped `>`
#     standing just before the URL blanked the URL out of the scope view. With
#     the only endpoint gone the segment fell out of scope and the call was
#     PERMITTED -- measured as a real false permit on this port
#   * the redirect rule read the same character as a stdout redirect and REFUSED
#     a command that redirects nothing at all, which is the false positive that
#     teaches an agent to route around the guard.
#
# Both are fixed here rather than in either walk, because one neutralisation
# upstream cannot disagree with itself the way two independent escape tests can.
# ODD/EVEN MATTERS: `\>` is a literal `>`, but `\\>` is an escaped BACKSLASH
# followed by a real operator, so only an odd run of backslashes escapes the `>`.
# Counting the run is the whole difference between this and a `tr`.
#
# Length-preserving like every other pass over this view: the escaping backslash
# and the `>` become two spaces, so the raw/blanked pairing offsets still line up.
# Quote state is untouched -- a backslash is only ever blanked when a `>` follows
# it, never when a quote does.
#
# Fails OPEN to the unchanged text if awk is unavailable, matching the scope
# helper beside it: that restores the previous behaviour rather than inventing a
# new failure mode on a host the guard already could not fully serve.
codex_guard_blank_escaped_gt() {
  CODEX_EGT="$1" LC_ALL=C awk '
    BEGIN {
      s = ENVIRON["CODEX_EGT"]; n = length(s); out = s; i = 1
      while (i <= n) {
        if (substr(s, i, 1) != "\\") { i++; continue }
        k = 0
        while (i + k <= n && substr(s, i + k, 1) == "\\") k++
        if ((k % 2) == 1 && i + k <= n && substr(s, i + k, 1) == ">") {
          out = substr(out, 1, i + k - 2) "  " substr(out, i + k + 1)
        }
        i = i + k
      }
      printf "%s", out
    }
  ' 2>/dev/null || printf '%s' "$1"
}

# Does this text name one of the three endpoints the recorder routes?
codex_guard_routed_endpoint() {
  case "$1" in
    */api/tasks/claim*|*/api/tasks/*/complete*|*/api/tasks/*/mark_reviewed*) return 0 ;;
  esac
  return 1
}

# Classify one segment. Echoes exactly one of flag|remote|pipe|redirect when
# the segment hides the response, and nothing when it does not.
#
# Order is deliberate: the flag rules run before the pipe rule so that
# `curl -o f | tee x` is reported as the flag it is rather than as a permitted
# pipe, and the redirect rule runs last because it is the only one that reads
# the segment as a whole rather than a stage.
# $1 = the RAW segment, $2 = the same segment with quoted runs blanked.
#
# THE TWO ARGUMENTS ARE NOT INTERCHANGEABLE, and getting this wrong is a silent
# full bypass rather than a rough edge. Stride-ness is judged on the RAW text,
# because this port's own documented call QUOTES its URL:
#
#     curl -X PATCH "$STRIDE_API_URL/api/tasks/$TASK_ID/complete"
#
# Blanking replaces that quoted run with spaces, so asking the blanked segment
# whether it names a routed endpoint answers NO for every call the skills
# document — and the guard would then permit precisely the calls it exists to
# refuse. Operator detection, by contrast, MUST use the blanked text, so that a
# `>` or a `-o` sitting inside a JSON payload is not read as a shell operator.
#
# Raw for "is this ours", blanked for "what does it do".
# Rule 4, extracted so the normal per-segment path and the above-ceiling
# whole-text path cannot drift apart on what counts as a redirect.
#
# Read the text as a whole: a redirect may sit anywhere in it. The fd word
# immediately before `>` is what separates stdout from stderr, and a
# stderr-only redirect MUST be permitted — it leaves the body on stdout, which
# is the whole point, so refusing it would be a false positive.
#
#   refused  : >   >>   1>   1>>   &>   &>>   >|   >&2
#   permitted: 2>   2>>   2>&1
codex_guard_redirect_kind() {
  printf '%s' "$1" | awk '
    {
      n = length($0)
      for (i = 1; i <= n; i++) {
        if (substr($0, i, 1) != ">") continue
        # W2184 reordered this. The stderr-only exemption is tested FIRST: the
        # other order refused `2>&2`, a stderr-to-stderr redirect that leaves the
        # body on stdout, which is precisely the false positive the pitfall names
        # -- and a sibling port permitted it, so the two disagreed.
        prev = (i > 1) ? substr($0, i - 1, 1) : " "
        if (prev == ">") continue                            # second > of >>
        if (prev == "2") {
          before = (i > 2) ? substr($0, i - 2, 1) : " "
          if (before ~ /[ \t]/ || i == 2) continue           # 2> 2>> 2>&1 2>&2
        }
        if (substr($0, i, 3) == ">&2") { print "redirect"; exit }
        if (prev == "&") { print "redirect"; exit }          # &> and &>>
        print "redirect"; exit
      }
    }
  ' 2>/dev/null
}

# $3, optional: "whole" for the above-ceiling path, where the entire command is
# judged as one segment because it was never blanked and so must not be split.
# There, the curl stage cannot be located reliably — a leading `cd "$X" &&` or
# `mkdir -p .stride;` makes the first command word something other than curl,
# and requiring it to BE curl silently permits the call. In whole mode the
# presence of curl as a word anywhere is enough, and every stage is scanned for
# hiding flags. That is deliberately blunter than the normal path: this branch
# is already the conservative one, and over-refusing a >100 KB command is a
# trade this guard is willing to make where under-refusing is not.
codex_guard_segment_kind() {
  local _cg_raw="$1" _cg_seg="$2" _cg_mode="${3:-}" _cg_stage _cg_word _cg_first=1 _cg_curl=0 _cg_rest

  # Scope is judged on raw text with redirect TARGETS blanked -- but only on the
  # segmented path. On the whole-mode path `$_cg_seg` is the UNBLANKED command,
  # so a `>` inside a live payload is indistinguishable from a real operator and
  # the token after it would be blanked out of the scope view. If that token were
  # the URL carrying the only endpoint, scope would be lost and the call
  # PERMITTED -- a false permit on exactly the conservative path that must not
  # have one. There, scope is judged on the raw text whole.
  if [ "$_cg_mode" = "whole" ]; then
    codex_guard_routed_endpoint "$_cg_raw" || return 0
  else
    codex_guard_routed_endpoint "$(codex_guard_scope_text "$_cg_raw" "$_cg_seg")" || return 0
  fi

  if [ "$_cg_mode" = "whole" ]; then
    for _cg_word in $_cg_seg; do
      case "${_cg_word##*/}" in
        curl) _cg_curl=1 ;;
      esac
    done
    [ "$_cg_curl" = "1" ] || return 0
    for _cg_word in $_cg_seg; do
      case "$_cg_word" in
        -O|--remote-name)          printf 'remote'; return 0 ;;
        # The whole-mode loop is a SECOND copy of the option scan, and the W2184
        # fix first landed only in the per-segment one -- so above the ceiling
        # --remote-name-all was still permitted while both siblings refused it.
        # Any option added to one of these loops belongs in both.
        --remote-name-all)         printf 'remote'; return 0 ;;
        -o|--output)               printf 'flag';   return 0 ;;
        --output=*)                printf 'flag';   return 0 ;;
        --*)                       continue ;;
        -*o)                       printf 'flag';   return 0 ;;
        -*O*)                      printf 'remote'; return 0 ;;
        -*o*)                      printf 'flag';   return 0 ;;
      esac
    done
    _cg_rest="$_cg_seg"
    _cg_first=1
    while [ -n "$_cg_rest" ]; do
      case "$_cg_rest" in
        *"|"*) _cg_stage="${_cg_rest%%|*}"; _cg_rest="${_cg_rest#*|}" ;;
        *)     _cg_stage="$_cg_rest";       _cg_rest="" ;;
      esac
      if [ "$_cg_first" = "0" ]; then
        _cg_word=$(codex_guard_cmd_word "$_cg_stage")
        if [ -n "$_cg_word" ] && [ "$_cg_word" != "tee" ]; then
          printf 'pipe'; return 0
        fi
      fi
      _cg_first=0
    done
    codex_guard_redirect_kind "$_cg_seg"
    return 0
  fi

  # --- stages, split on a single `|` ---------------------------------------
  _cg_rest="$_cg_seg"
  while [ -n "$_cg_rest" ]; do
    case "$_cg_rest" in
      *"|"*) _cg_stage="${_cg_rest%%|*}"; _cg_rest="${_cg_rest#*|}" ;;
      *)     _cg_stage="$_cg_rest";       _cg_rest="" ;;
    esac
    _cg_word=$(codex_guard_cmd_word "$_cg_stage")

    if [ "$_cg_word" = "curl" ]; then
      _cg_curl=1
      # Rule 1 / Rule 2 — the response never reaches stdout at all.
      for _cg_word in $_cg_stage; do
        case "$_cg_word" in
          -O|--remote-name)          printf 'remote'; return 0 ;;
          # W2184: named BEFORE the generic `--*` arm below, which skipped it
          # wholesale. It writes bodies to local files exactly as -O does, and it
          # was permitted here while a sibling port refused it.
          --remote-name-all)         printf 'remote'; return 0 ;;
          -o|--output)               printf 'flag';   return 0 ;;
          --output=*)                printf 'flag';   return 0 ;;
          --)                        break ;;
          --*)                       continue ;;
          -*o)                       printf 'flag';   return 0 ;;
          -*O*)                      printf 'remote'; return 0 ;;
          -*o*)                      printf 'flag';   return 0 ;;
        esac
      done
      _cg_first=0
      continue
    fi

    # Rule 3 -- anything downstream of the curl stage that is not `tee` eats the
    # body. `tee` is the one pass-through: it leaves stdout unchanged.
    #
    # W2184 made this an ALLOWLIST. It was a five-name denylist, and the
    # cross-port matrix found the consequence: `| python3 -m json.tool`,
    # `| xargs echo` and `| cat` were PERMITTED here while both sibling ports
    # refused them. A closed list silently permits every consumer nobody thought
    # to name, and the question the guard actually asks is whether the response
    # still reaches stdout -- to which only `tee` answers yes.
    if [ "$_cg_first" = "0" ] && [ "$_cg_curl" = "1" ] && [ -n "$_cg_word" ] \
       && [ "$_cg_word" != "tee" ]; then
      printf 'pipe'; return 0
    fi
    [ "$_cg_first" = "1" ] && _cg_first=0
  done

  [ "$_cg_curl" = "1" ] || return 0

  # --- Rule 4 — a shell redirect takes stdout off the pipe entirely --------
  codex_guard_redirect_kind "$_cg_seg"
  return 0
}

# The refusal document. Codex documents three equivalent ways for a PreToolUse
# hook to deny a call; this emits the CURRENT one on stdout and, belt and
# braces, the exit-2 form on stderr.
#
# WHY hookSpecificOutput and not the `{"decision":"block"}` this port's Stop
# gate emits: the port's rule has always been "emit the document the event in
# hand documents". For Stop that is decision/reason; for PreToolUse the docs
# name decision/reason as LEGACY and permissionDecision as current. Following
# the same rule to a different event gives a different document, and that is
# the rule being applied rather than drift. The two shapes are NOT combined in
# one object: a foreign key risks rejection by a strict parser, and a rejected
# document fails OPEN.
#
# A blank reason degrades a Codex block into a hook FAILURE, so every branch
# here selects a non-empty literal and nothing is interpolated.
codex_guard_refuse() {
  local _cg_kind="$1" _cg_msg _cg_doc

  case "$_cg_kind" in
    flag)
      _cg_msg='Refused: this writes the Stride response to a file with -o/--output, so it never reaches stdout. The PostToolUse recorder reads the completion body off stdout to write .stride/.loop-state.json, and the Stop gate reads that file. Hidden, the record is never written and the gate permits an early stop with the task still in Doing — silently. Let the body print, and pipe it through tee if you also want it on disk -- append | tee <file> and the body still reaches stdout.'
      ;;
    remote)
      _cg_msg='Refused: -O/--remote-name writes the Stride response to a local file named after the URL, so it never reaches stdout. The PostToolUse recorder reads the completion body off stdout to write .stride/.loop-state.json, and the Stop gate reads that file. Hidden, the record is never written and the gate permits an early stop with the task still in Doing — silently. Let the body print, and pipe it through tee if you also want it on disk -- append | tee <file> and the body still reaches stdout.'
      ;;
    pipe)
      _cg_msg='Refused: piping the Stride response into a transformer (jq, head, awk, grep, sed) consumes it before the PostToolUse recorder sees it. That recorder reads the completion body off stdout to write .stride/.loop-state.json, and the Stop gate reads that file. Consumed, the record is never written and the gate permits an early stop with the task still in Doing — silently. tee is the one pipe that is safe here: it passes stdout through unchanged.'
      ;;
    redirect)
      _cg_msg='Refused: redirecting the Stride response with > or >> takes it off stdout, where the PostToolUse recorder reads the completion body to write .stride/.loop-state.json. The Stop gate reads that file. Redirected, the record is never written and the gate permits an early stop with the task still in Doing — silently. Use | tee <file> instead, which writes the file AND leaves the body on stdout; a stderr-only redirect (2>, 2>>, 2>&1) is fine and is not refused.'
      ;;
    *)
      return 0
      ;;
  esac

  # (W3407) A refused command does not run.
  stride_turn_command end
  _cg_doc=$(jq -nc --arg r "$_cg_msg" '
    {hookSpecificOutput: {
       hookEventName: "PreToolUse",
       permissionDecision: "deny",
       permissionDecisionReason: $r}}' 2>/dev/null) || _cg_doc=""

  # No document means no jq, and a hook that cannot speak must not pretend to.
  # The exit-2 form still carries the refusal, and it is documented as
  # equivalent, so the call is still denied.
  [ -n "$_cg_doc" ] && printf '%s\n' "$_cg_doc"
  printf '%s\n' "$_cg_msg" >&2
  exit 2
}

# (W3331) Complete started and the skipped events, posted from the pre phase
# once the guard has passed a completion call: Codex has no after_doing runner,
# and the post must reach the server while the claim is still held (a task with
# no review is Done once the call succeeds, and a later post is answered 409).
# $1 is the command. The documented completion URL carries its task id in a
# shell variable ($TASK_ID), so the id comes from the heartbeat claim record
# when the segment is that variable; a literal numeric id must match that
# record (stride_step_post refuses any other), and any other segment (another
# task's identifier, another variable) sends nothing, as the porting guide's
# section 23 says. The skipped events come from
# .stride/.outcomes-<stem>.json, the file the completing skill merges into the
# body as $oc[0]: its workflow_steps are the ones sent. The stem is the
# identifier .stride/.claim-state.json records for the claim, else the numeric
# id, the skill's own stem rule. A symlinked .stride/ or file sends complete
# started alone. Never fails, prints
# nothing, and is bounded by the step post's 2-second limit.
codex_step_post_complete() {
  local _cmd="${1:-}" _out _tid _seg _ident="" _oc="" _stem _f
  case "$_cmd" in
    */api/tasks/*/mark_reviewed*) return 0 ;;
    */api/tasks/*/complete*) : ;;
    *) return 0 ;;
  esac
  [ -f "$ENV_CACHE" ] || return 0
  _out=$(stride_heartbeat_read_cache) || return 0
  _tid=${_out%%$'\n'*}
  case "$_tid" in '' | *[!0-9]*) return 0 ;; esac
  _seg=${_cmd#*/api/tasks/}
  _seg=${_seg%%/*}
  case "$_seg" in
    '$TASK_ID' | '${TASK_ID}' | '"$TASK_ID"' | '"${TASK_ID}"') : ;;
    '' | *[!0-9]*) return 0 ;;
    *) _tid=$_seg ;;
  esac
  if [ -f "$CLAIM_STATE_FILE" ] && [ ! -L "$CLAIM_STATE_FILE" ]; then
    _ident=$(jq -r '
      if type == "object" and (.identifier | type) == "string"
         and (.identifier | test("\\A[A-Za-z0-9_-]{1,64}\\z"))
      then .identifier else empty end' "$CLAIM_STATE_FILE" 2>/dev/null | head -n 1)
  fi
  if [ -d "$PROJECT_DIR/.stride" ] && [ ! -L "$PROJECT_DIR/.stride" ]; then
    for _stem in "$_ident" "$_tid"; do
      [ -n "$_stem" ] || continue
      _f="$PROJECT_DIR/.stride/.outcomes-$_stem.json"
      if [ -f "$_f" ] && [ ! -L "$_f" ]; then
        _oc=$_f
        break
      fi
    done
  fi
  stride_step_post_complete "$_tid" "$_oc"
  return 0
}

if [ "$PHASE" = "pre" ]; then
  # PATHNAME EXPANSION OFF for the whole guard. The word loops below split the
  # command on IFS deliberately — that is how a stage becomes argv — but an
  # unquoted glob that survives quote blanking (`-d @*.json`) would then be
  # expanded against whatever directory the hook happens to run in, and the
  # guard's verdict must not depend on the contents of a directory. No false
  # positive is reachable today (a matched filename would have to begin with
  # `-` and contain `o`), which is exactly why this is worth pinning now rather
  # than after one is. Set once here and never restored: every path out of this
  # arm exits the process.
  set -f

  # BYTES EVERYWHERE, and this is a correctness requirement rather than a
  # preference. The guard measures and slices the command in TWO languages:
  # awk (`length`, `substr`) and bash (`${#var}`). Under a UTF-8 locale those
  # disagree — awk counts BYTES, bash counts CHARACTERS, so one em dash is 3 to
  # one and 1 to the other. The raw and blanked views are cut at SHARED
  # OFFSETS, so any disagreement desynchronises them and segments are sliced in
  # the wrong places.
  #
  # Not a rough edge: a handful of em dashes in a completion note — ordinary
  # prose, and this port's own payloads are full of it — was enough to let a
  # hiding flag through a later segment. `LC_ALL=C` puts both languages on
  # bytes so the offsets agree by construction. Exported, so awk children
  # inherit it.
  LC_ALL=C
  export LC_ALL

  # Cheapest possible rejection first: the overwhelming majority of Bash calls
  # in a session are not Stride API calls at all, and this arm runs on the
  # interactive path in front of every one of them.
  case "$COMMAND" in
    *curl*) ;;
    *) exit 0 ;;
  esac
  codex_guard_routed_endpoint "$COMMAND" || exit 0

  # Join line continuations so a command split across lines is read as the one
  # command it is.
  CG_RAW=$(printf '%s' "$COMMAND" | tr '\n' '\036')
  CG_RAW="${CG_RAW//\\$'\036'/ }"
  CG_RAW="${CG_RAW//$'\036'/$'\n'}"

  CG_ONE_SEGMENT=0
  if [ "${#CG_RAW}" -le "$CODEX_GUARD_MAX_SCAN" ]; then
    CG_BL=$(codex_guard_blank_quotes "$CG_RAW")
  else
    # Above the ceiling the scan goes stateless: no blanking, and the raw text
    # is its own operator view.
    #
    # AND THE COMMAND IS NOT SEGMENTED. That second half is not an optimisation,
    # it is what makes this path safe, and leaving it out is a false PERMIT
    # rather than the false refusal one would expect. With blanking off, every
    # `;` and `&&` inside the quoted payload becomes a separator, so an ordinary
    # completion note containing prose ("...the writer; use -o to save") shatters
    # the command into fragments. The endpoint then sits in one fragment and the
    # `-o` in another, and a per-fragment check finds a hiding flag with no
    # endpoint beside it and waves it through. Measured exactly that way: a
    # 110 KB completion call with `-o` was PERMITTED.
    #
    # Treating the whole text as ONE segment restores the property this path is
    # supposed to have — raw text is a superset of the blanked text, so judging
    # it whole can only ever over-refuse.
    CG_BL="$CG_RAW"
    CG_ONE_SEGMENT=1
  fi

  # Neutralise the shell's GROUPING characters in the operator view, each
  # replaced by a space so the substitution is LENGTH-PRESERVING and the pairing
  # offsets still hold. W2184: without this a curl inside a command
  # substitution, a subshell or a brace group is invisible to the command-word
  # scan and the whole segment is skipped. Quoted spans are already blanked, so
  # a `(` surviving here is real syntax rather than payload.
  CG_BL=$(printf '%s' "$CG_BL" | LC_ALL=C tr '()`{}' '     ')

  # Same idea, one character further: an escaped `>` is not an operator either.
  # A `tr` cannot do this one -- it has to count the backslash run to tell `\>`
  # from `\\>` -- so it is its own pass. Placed here so the scope walk and the
  # redirect rule both inherit it, and before the length check below, which it
  # cannot disturb: two characters in, two spaces out.
  CG_BL=$(codex_guard_blank_escaped_gt "$CG_BL")

  # Blanking is length-preserving by construction, which is what lets the two
  # views be cut at the SAME offsets below. If that ever stops holding, FAIL
  # CLOSED: scan the raw text as its own operator view.
  #
  # An earlier revision tried to REPAIR a mismatch instead, padding or
  # truncating the blanked view to match. That was wrong, and wrong in the
  # direction that matters: padding or truncating shifts every offset after the
  # adjustment, so the segments are cut in the wrong places and a hidden call in
  # a later segment is silently PERMITTED. A repair that moves the offsets
  # cannot fix a problem that is about the offsets.
  #
  # Falling back to raw does over-refuse — payload characters read as live shell
  # syntax — and that is the acceptable direction here, because an over-refusal
  # is loud and recoverable while a missed hide is silent and loses the task. The
  # `LC_ALL=C` above is what makes this branch essentially unreachable; it is the
  # backstop, not the plan.
  if [ "${#CG_BL}" -ne "${#CG_RAW}" ]; then
    CG_BL="$CG_RAW"
  fi

  # Segments: a `;`, `&&`, `||` or newline starts a new command, and each is
  # judged on its own. Attributing a redirect to the wrong segment is the
  # classic false positive here — `curl ... ; echo done > log` hides nothing.
  #
  # The boundaries are found in the BLANKED view, so a `;` inside a quoted JSON
  # payload does not split a command in half; each segment is then cut from BOTH
  # views at those same offsets and the pair travels together.
  CG_KIND=""
  if [ "$CG_ONE_SEGMENT" = "1" ]; then
    CG_KIND=$(codex_guard_segment_kind "$CG_RAW" "$CG_BL" whole)
    [ -n "$CG_KIND" ] && codex_guard_refuse "$CG_KIND"
    codex_step_post_complete "$COMMAND" > /dev/null 2>&1 || :
    exit 0
  fi

  while IFS= read -r -d $'\036' CG_PAIR; do
    CG_SEG_RAW="${CG_PAIR%%$'\037'*}"
    CG_SEG_BL="${CG_PAIR#*$'\037'}"
    [ -n "$CG_SEG_RAW" ] || continue
    CG_KIND=$(codex_guard_segment_kind "$CG_SEG_RAW" "$CG_SEG_BL")
    [ -n "$CG_KIND" ] && codex_guard_refuse "$CG_KIND"
  done < <(codex_guard_split_pairs "$CG_RAW" "$CG_BL")

  # (W3331) The guard passed: the completion goes out next.
  codex_step_post_complete "$COMMAND" > /dev/null 2>&1 || :
  exit 0
fi

# --- Routing --------------------------------------------------------------
# Only the two events this task owns are routed. Note the Codex-specific
# wrinkle: its /complete curl is piped through `| tee .stride/.last-api-
# response.json` (README.md). `tee` passes stdout through unchanged, so both
# the routing match and the payload read below are unaffected — but that
# pipeline is precisely why the cache hazard is live in this port.
HOOK_NAME=""

# (D514) Whether a command only READS text that names the claim endpoint, such
# as a search of the docs. Routed as a claim, it deleted the held task's claim
# pointer and claim id, and now it would also warn about a claim that was never
# made. True only when the text names no curl, substitutes no command, and
# every stage of every segment naming the endpoint is a reader from the list,
# so anything unsure is still a claim. A subshell: its settings stay in it.
codex_claim_only_mentioned() (
  set -f
  LC_ALL=C
  export LC_ALL
  case "$1" in *curl*) exit 1 ;; esac
  # A substitution can run a client inside a reader's own arguments.
  case "$1" in *'$('* | *'<('* | *'>('* | *'`'*) exit 1 ;; esac
  [ "${#1}" -le "$CODEX_GUARD_MAX_SCAN" ] || exit 1
  _bl=$(codex_guard_blank_quotes "$1")
  # Only a blanking that failed gives another length, so no test reaches this.
  [ "${#_bl}" -eq "${#1}" ] || exit 1
  # The splitter below does not split on a lone `&`, so what follows one would
  # go unread. `&&`, `>&` and `&>` are not that.
  _amp=${_bl//&&/}
  _amp=${_amp//>&/}
  _amp=${_amp//&>/}
  case "$_amp" in *'&'*) exit 1 ;; esac
  while IFS= read -r -d $'\036' _pair; do
    case "${_pair%%$'\037'*}" in */api/tasks/claim*) ;; *) continue ;; esac
    _rest="${_pair#*$'\037'}|"
    while [ -n "$_rest" ]; do
      case "$(codex_guard_cmd_word "${_rest%%|*}")" in
        grep | egrep | fgrep | rg | ag | git | cat | sed | head | tail | less | wc | sort | ls) ;;
        *) exit 1 ;;
      esac
      _rest=${_rest#*|}
    done
  done < <(codex_guard_split_pairs "$1" "$_bl")
  exit 0
)

case "$PHASE" in
  post)
    case "$COMMAND" in
      */api/tasks/claim*)
        codex_claim_only_mentioned "$COMMAND" || HOOK_NAME="before_doing"
        ;;
      */api/tasks/*/mark_reviewed*)
        # Matched and then deliberately left unrouted, so a reader does not
        # think it falls through to the /complete arm below. after_review is
        # out of W2141's scope.
        HOOK_NAME=""
        ;;
      */api/tasks/*/complete*)
        HOOK_NAME="before_review"
        ;;
    esac
    ;;
esac

[ -n "$HOOK_NAME" ] || exit 0

# NOTE (W2181): the `before_doing` arm used to sit HERE. It now sits below the
# helper definitions, because it also writes the claim pointer and so needs
# own_call_response_payload — and a second copy of that read is exactly what
# this port must not grow, since the whole point of that function's name is
# that there is only one of it. The move is behaviour-preserving: everything
# between this point and the arm's new home is a function DEFINITION, so
# nothing that ran before the arm runs after it now.

# --- Response payload for THIS call ---------------------------------------
# Named `own_call_response_payload`, not `extract_response_payload`, and the
# name is load-bearing. The Claude Code original lost a review round because a
# plausibly-named helper turned out to be canonical-file-first.
#
# This function reads ONLY from $INPUT. It performs ZERO file reads, and in
# particular it must never read:
#
#     $PROJECT_DIR/.stride/.last-api-response.json
#
# That file survives ACROSS calls. On a completion whose response was
# truncated — or which 422'd — a cache-backed read resolves the PREVIOUS
# claim's payload, which carries both `.data.identifier` and
# `.data.needs_review` at the right types, and so records a completion that
# never happened. The hazard is not hypothetical in this port: the Codex
# skills tee every /complete response into exactly that path.
#
# There is deliberately no Tier-2 fallback. A harness-truncated success simply
# records nothing, which is the safe direction.
own_call_response_payload() {
  local _hook_input="${1:-}" _response _payload

  [ -n "$_hook_input" ] || return 0

  _response=$(printf '%s' "$_hook_input" | jq -r '
    .tool_response // .tool_output // .output // .result.stdout // ""
  ' 2>/dev/null || echo "")
  [ -n "$_response" ] || return 0

  if printf '%s' "$_response" | jq -e 'type == "object" and has("stdout")' > /dev/null 2>&1; then
    _payload=$(printf '%s' "$_response" | jq -r '.stdout // ""' 2>/dev/null)
  else
    _payload="$_response"
  fi

  printf '%s' "$_payload"
}

# --- (D514) The claim reply inside a claim command's mixed output ----------
# A port of stride D511. Codex may hand the hook more than the reply: its own
# exit-code and timing lines, a directory listing before the request, a line
# echoed after it, a status code. The claim arm reads this call's output as ONE
# JSON document, so any other text used to lose the claim id, the claim
# pointer, the task file or the attachments without a word. These helpers find
# the reply first. They read only what THIS call printed (property 2 at the
# top). claim_json_objects and classify_claim_output are stride's functions
# byte for byte; test-stride-hook.sh Group 51 holds that parity.

# One line, fixed text: it never quotes the reply, the token or the URL. It
# holds no double quote or backslash, so it goes into JSON as it is.
STRIDE_CLAIM_WARNING="Stride: the hook could not save a claim id from this claim command. If the claim succeeded, it gets no heartbeats and no step events, so it can expire during the work, and its .stride/.task-<IDENTIFIER>.json may be missing. To repair it, write two lines to .stride/.heartbeat-claim, TASK_ID='<data.id>' and TASK_CLAIM_ID='<claim_id>', with both values from this claim's own reply, only if each is a whole number (digits only). Next time, let the claim command print nothing but the reply."

# Prints every top-level JSON object in the text on stdin, raw, one per line,
# and a line `!cut` when an object is broken or never closes. The text is read
# as records separated by `"`, so string contents are skipped whole and only the
# short runs between strings are walked: linear in the size of the output.
#
# The output is untrusted, and a task's own text can hold JSON shaped like a
# claim reply, so an object INSIDE a broken or cut-off one must never be taken
# for a top-level one. In JSON a nested object always follows `:`, `,` or `[`,
# with nothing but JSON punctuation back to the last string, and is always
# followed by `,`, `]` or `}`. An object with either mark is refused, wherever
# the output starts, so a reply that lost its beginning gives nothing. After one
# refusal only an object at the start of a line counts.
#
# A newline between tokens becomes a space, which JSON treats the same; every
# number and string keeps its own bytes. jq judges the result, not this scan.
claim_json_objects() {
  LC_ALL=C awk '
    BEGIN { RS = "\""; FS = "\001" }
    { P[NR] = $0 }
    # Whether the string part k ends in an escaped quote.
    function escaped(k,   n, t) {
      t = P[k]; n = length(t)
      while (n > 0 && substr(t, n, 1) == "\\") n--
      return (length(t) - n) % 2
    }
    # Walks the object whose first key opens after part i. Returns the part it
    # closes in (and the offset in ENDPOS), 0 when it is not JSON, -1 when the
    # text ends first. k, a global, is left at the last part it read.
    function walk(i,   d, j, n, c, t) {
      d = 1; k = i
      while (1) {
        # A string: parts k+1 on, up to the first quote that is not escaped.
        for (k++; k < N; k++) {
          if (index(P[k], "\n")) return 0
          if (!escaped(k)) break
        }
        if (k >= N) return -1
        k++
        t = P[k]
        if (t !~ /^[ \t\r\n]*[]:,}]/) return (k == N && t ~ /^[ \t\r\n]*$/) ? -1 : 0
        n = length(t)
        for (j = 1; j <= n; j++) {
          c = substr(t, j, 1)
          if (c == "{" || c == "[") d++
          else if (c == "}" || c == "]") { if (--d == 0) { ENDPOS = j; return k } }
          else if (c !~ /[-+0-9.eEtrufalsn:, \t\r\n]/) return 0
        }
        if (k >= N) return -1
        if (t !~ /[{,:[][ \t\r\n]*$/) return 0
      }
    }
    function flat(t) { gsub(/[\r\n]/, " ", t); return t }
    END {
      N = NR; i = 1; strict = 0
      while (i < N) {
        if (match(P[i], /[{][ \t\r\n]*$/)) {
          pre = substr(P[i], 1, RSTART - 1); from = RSTART
          line_start = (pre == "") ? (i == 1) : (substr(pre, length(pre), 1) == "\n")
          nested = (pre ~ /(:|,|\[)[ \t\r\n]*$/ && pre ~ /^[][{},:+0-9.eEtrufalsn \t\r\n-]*$/)
          if (nested) { strict = 1; print "!cut" }
          else if (line_start || !strict) {
            r = walk(i)
            if (r > 0 && substr(P[r], ENDPOS + 1) ~ /^[ \t\r\n]*[]},:]/) {
              strict = 1; print "!cut"
              P[r] = substr(P[r], ENDPOS + 1); i = r
              continue
            }
            if (r > 0) {
              printf "%s", flat(substr(P[i], from))
              for (j = i + 1; j < r; j++) printf "\"%s", flat(P[j])
              printf "\"%s\n", flat(substr(P[r], 1, ENDPOS))
              P[r] = substr(P[r], ENDPOS + 1); i = r
              continue
            }
            strict = 1
            print "!cut"
            # A failed walk may read far, so stop once such walks have read
            # the text 20 times over: it holds no reply worth the time.
            spent += k - i
            if (spent > 20 * N) exit
          }
        }
        i++
      }
    }
  ' 2>/dev/null
}

# Reads a claim command's whole output on stdin. The first line of the result
# is one word, and the raw JSON follows for the first three:
#   reply       a claim reply that carries a claim_id
#   reply-old   a claim reply with none (an older server)
#   refused     the server's error body: nothing was claimed
#   unreadable  no reply, a cut-off one, or two that differ
# A leading `clean ` says the output was that one document and nothing else.
classify_claim_output() {
  local _text _kind
  _text=$(cat)
  # An error member that is null, false or empty reports no error. A bare task
  # (`jq .data`) lost its claim id on the way here; an older server never sent
  # one, but does wrap the task in `data`.
  _kind=$(printf '%s' "$_text" | jq -rs '
    def failed: [.error, .errors] | any(. != null and . != false and . != "" and . != [] and . != {});
    if length != 1 then "mixed"
    else .[0]
      | if type != "object" then "unreadable"
        elif ((.data? | objects | .id) // .id) != null and .claim_id != null then "reply"
        elif ((.data? | objects | .id) // null) != null then "reply-old"
        elif .id == null and .claim_id == null and failed then "refused"
        else "unreadable" end
    end' 2>/dev/null) || _kind="mixed"
  if [ "$_kind" != "mixed" ]; then
    printf 'clean %s\n%s' "$_kind" "$_text"
    return 0
  fi
  # Mixed output is judged more strictly than a lone document: only the
  # envelope a claim answers with counts, so a bare task or another endpoint's
  # response printed beside it does not. The same reply printed twice is one
  # reply. An error body after the reply means the reply is not this call's.
  # Refused needs that body to come last: what follows one may be a retry.
  printf '%s' "$_text" | claim_json_objects | jq -Rnr '
    def failed: [.error, .errors] | any(. != null and . != false and . != "" and . != [] and . != {});
    [inputs | . as $raw
      | if $raw == "!cut" then {cut: true}
        else (try fromjson catch {}) | objects
          | if (.data | type) == "object" and (.data.id | type) == "number"
               and ((.claim_id | type) == "number"
                    or ((.hook | type) == "object" and .hook.name == "before_doing"))
            then {raw: $raw, reply: true, key: [.data.id, .claim_id]}
            elif .claim_id == null and failed then {raw: $raw, err: true}
            else {other: true} end
        end] as $all
    | [$all[] | select(.reply)] as $r
    | ([$all[] | select(.reply or .err)] | last // {}) as $last
    | if ($r | length) > 0 and ($r | map(.key) | unique | length) == 1 and ($last.err | not)
      then (if $r[0].key[1] == null then "reply-old" else "reply" end), $r[0].raw
      elif ($r | length) == 0 and ($all | last // {}).err and ([$all[] | select(.cut)] | length) == 0
      then "refused", $last.raw
      else "unreadable" end' 2>/dev/null || printf 'unreadable\n'
}

# Sets CLAIM_PAYLOAD to the one JSON document the claim arm may read, and
# CLAIM_OUTPUT_KIND to classify_claim_output's word for it. $1 is this call's
# output and $2 the claim id .heartbeat-claim held before it. Output that is one
# document already is handed on untouched, so a clean claim behaves as before;
# otherwise the payload is the reply alone, or nothing. The arm's own checks of
# the payload are unchanged and still decide what is recorded.
CLAIM_PAYLOAD=""
CLAIM_OUTPUT_KIND="unreadable"
read_claim_output() {
  local _found _kind
  _found=$(printf '%s' "${1:-}" | classify_claim_output)
  _kind=${_found%%$'\n'*}
  CLAIM_PAYLOAD=${_found#*$'\n'}
  case "$_kind" in
    reply | "clean reply")
      # A new claim always has a new id. The id the record already holds means
      # the command printed an earlier claim's reply and none of its own.
      if [ -n "${2:-}" ] && [ "$(printf '%s' "$CLAIM_PAYLOAD" | jq -r .claim_id 2>/dev/null)" = "$2" ]; then
        _kind="unreadable"
      fi ;;
  esac
  case "$_kind" in
    "clean "*) _kind=${_kind#clean } ;;
    reply | reply-old | refused) ;;
    *) _kind="unreadable"; CLAIM_PAYLOAD="" ;;
  esac
  CLAIM_OUTPUT_KIND="$_kind"
}

# Whether this claim ends without its id in .heartbeat-claim. An older server's
# reply has none to save and a refused claim has nothing to report on.
claim_id_was_lost() { # $1 = the claim id read from the reply, or empty
  case "$CLAIM_OUTPUT_KIND" in reply-old | refused) return 1 ;; esac
  [ -n "$1" ] && [ "$(stride_heartbeat_read_cache | sed -n 2p)" = "$1" ] && return 1
  return 0
}

# The warning in the one shape this port tells the agent anything with, the
# stop message's: exit 0, no decision, so it never blocks the tool call.
claim_warning_json() {
  printf '{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"%s"},"systemMessage":"%s"}\n' \
    "$STRIDE_CLAIM_WARNING" "$STRIDE_CLAIM_WARNING"
}

# --- Loop-state helpers ----------------------------------------------------
# Structurally keep response bodies and task free text out of the file: every
# string that reaches it must first match a conservative charset. A value that
# fails this is refused rather than sanitised — the file records two
# identifiers, and anything not identifier-shaped does not belong in it.
#
# IMPORTANT, so a later maintainer does not lean on this for the wrong thing:
# this is a SHAPE filter, not a credential filter. A Stride bearer token of the
# form `stride_dev_<hex>` is entirely inside this character class and under the
# length cap, so it would pass unchanged if it ever reached here. What actually
# keeps the token out is upstream — the token lives only in
# `.tool_input.command`, and the two recorded strings are read through single
# enumerated key paths that cannot resolve to it. If those reads are ever
# widened (a `..` scan, a wildcard, an extra fallback key), add an explicit
# credential-shape refusal; do NOT assume this gate is a backstop for secrets.
# What it does exclude is prose and structured bodies, which carry spaces,
# quotes, braces and newlines.
loop_state_safe() {
  [ -n "${1:-}" ] || return 1
  [ "${#1}" -le 64 ] || return 1
  # The character set is ENUMERATED, never written as A-Z / a-z ranges. A glob
  # bracket RANGE is collation-ordered rather than codepoint-ordered on bash
  # < 5.0 (macOS ships 3.2) under a UTF-8 locale, so `A-Z` there also swallows
  # accented Latin letters. An explicit enumeration has no collation order to
  # depend on, so every port and locale agrees on every input.
  case "$1" in
    *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_.:-]*) return 1 ;;
  esac
  return 0
}

# A payload describes a SUCCESSFUL completion only when it carries the two
# fields the state file is built from, AT THE RIGHT JSON TYPES. Every
# non-success body the API emits (validation errors, 404s, 422s) lacks `.data`
# entirely, so this is the discriminator — a 422 body lands on stdout exactly
# like a success and would otherwise be indistinguishable from one.
#
# `type ==` is load-bearing, not decoration: `jq -r` prints the STRING "true"
# and the BOOLEAN true identically, so a body carrying `"needs_review":"true"`
# would survive a later text comparison.
loop_state_payload_ok() {
  printf '%s' "${1:-}" | jq -e '
    try (
      (.data.identifier | type == "string" and length > 0)
      and (.data.needs_review | type == "boolean")
    ) catch false
  ' > /dev/null 2>&1
}

# Atomic and never fatal, through stride_record: a failure at any point leaves
# no temp behind, and the function still returns 0. (D601) A linked .stride and a
# path that is no regular file are refused, and a link at the path is replaced,
# never written through.
write_loop_state() {
  stride_record "$LOOP_STATE_FILE" 'the loop state' "$1"
}

# (W3262, a port of stride W3261) Records the claim record's task:claim pair in
# .stride/.heartbeat-completed once a completion has succeeded ($1 is the
# success payload). The heartbeat then treats that pair as no claim, so the
# record kept for after_goal sends a session signal rather than a task
# heartbeat whose 409 would print the stop message. The next claim writes a
# new claim id, so the marker stops matching.
record_completed_claim() {
  local _out _tid _rest _cid _id _file="$PROJECT_DIR/.stride/.heartbeat-completed"
  [ -f "$ENV_CACHE" ] || return 0
  stride_dir_ok || return 0
  _out=$(stride_heartbeat_read_cache) || return 0
  _tid=${_out%%$'\n'*}
  _rest=${_out#*$'\n'}
  _cid=${_rest%%$'\n'*}
  case "$_tid:$_cid" in
    *[!0-9:]* | :* | *:) return 0 ;;
  esac
  _id=$(printf '%s' "${1:-}" | jq -r '.data.id // empty | tostring' 2>/dev/null || echo "")
  [ "$_id" = "$_tid" ] || return 0
  printf '%s:%s\n' "$_tid" "$_cid" | stride_state_write "$_file"
  # (W3389) After the marker, so a waiting-signal worker still running is
  # stopped by its gate. No end is sent: completing the task ends the wait.
  rm -f "$PROJECT_DIR/.stride/.user-wait.$_tid.$_cid."* \
    "$PROJECT_DIR/.stride/.user-wait-on.$_tid.$_cid" \
    "$PROJECT_DIR/.stride/.turn-wait.$_tid.$_cid."* 2>/dev/null
  return 0
}

# Self-gates on before_review — the routing above maps post + /complete to it.
record_loop_state_for_completion() {
  local _payload _ident _needs _sid _json

  [ "${HOOK_NAME:-}" = "before_review" ] || return 0

  _payload=$(own_call_response_payload "$INPUT")

  if ! loop_state_payload_ok "$_payload"; then
    # A 422 legitimately records nothing, and announcing every failed
    # completion would be noise. An UNPARSABLE body is the different case: the
    # completion may well have succeeded server-side and the evidence is
    # simply lost, which is indistinguishable from "nothing to record" unless
    # said. `jq empty`, not `jq -e .`: -e sets its exit status from the VALUE,
    # so a body of `false` or `null` — both well-formed — would be announced
    # as unparsable, and an ABSENT body would exit 4 on no input. `empty`
    # fails only on a genuine parse error, and the -n guard keeps "no body at
    # all" out of a channel that claims a body failed to parse.
    if [ -z "$_payload" ]; then
      # ABSENT or EMPTY body. W2181: this used to return in silence, and the
      # silence was the bug. This is the single most consequential outcome the
      # recorder has — the completion may well have succeeded server-side,
      # the loop state is NOT written, and the Stop gate will therefore permit
      # an early stop with the task still in Doing. Saying nothing here is
      # indistinguishable from a task that was never completed at all.
      #
      # The `pre` guard above now refuses the commands that cause this
      # deliberately, so reaching here means something the guard cannot see:
      # a harness-truncated response, a dropped connection, a tool wrapper
      # that swallowed the body. The guard narrows this path; it does not
      # close it, which is exactly why the announcement still has to exist.
      printf 'stride-hook: no completion response reached this hook; no loop state recorded, so the Stop gate cannot tell this task was completed\n' >&2
    elif ! printf '%s' "$_payload" | jq empty > /dev/null 2>&1; then
      printf 'stride-hook: completion response was unparsable; no loop state recorded\n' >&2
    fi
    # A body that parsed but is not a success (a 422, a 404) legitimately
    # records nothing and stays SILENT: the task genuinely was not completed,
    # so there is nothing for the gate to miss and announcing every failed
    # completion would be noise. Only the two branches above are anomalies.
    return 0
  fi

  # (W3262) Only a success reaches here, so a 422 writes no marker.
  record_completed_claim "$_payload"

  _ident=$(printf '%s' "$_payload" | jq -r '.data.identifier' 2>/dev/null || echo "")
  _needs=$(printf '%s' "$_payload" | jq -r '.data.needs_review' 2>/dev/null || echo "")
  loop_state_safe "$_ident" || return 0
  case "$_needs" in true|false) ;; *) return 0 ;; esac

  # The session id is the only field OF THE RECORD read out of $INPUT, and the
  # read is a single named key. $INPUT also carries the Bearer token, inside
  # `.tool_input.command` — never widen this into a search, a `..` scan, or a
  # fallback that could resolve to the command. Codex may supply no session id
  # at all, as Copilot does not, so "unknown" is an ordinary outcome and no
  # consumer may depend on this field.
  _sid=$(printf '%s' "$INPUT" | jq -r '.session_id // .sessionId // .session.id // empty' 2>/dev/null || echo "")
  [ -n "$_sid" ] || _sid="${CODEX_SESSION_ID:-}"
  [ -n "$_sid" ] || _sid="${CLAUDE_SESSION_ID:-}"
  loop_state_safe "$_sid" || _sid="unknown"

  # --argjson (never --arg) for needs_review: it is already proven to be
  # exactly `true` or `false` above, and --arg would stringify it — precisely
  # the cross-port type divergence this record exists to avoid.
  _json=$(jq -nc \
    --arg ident "$_ident" \
    --argjson needs "$_needs" \
    --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --arg sid "$_sid" \
    '{identifier: $ident, needs_review: $needs, completed_at: $ts, session_id: $sid}' \
    2>/dev/null) || return 0
  [ -n "$_json" ] || return 0

  write_loop_state "$_json"
  return 0
}

# A claim pointer is a SUCCESSFUL claim only when the body carries an
# identifier at the right type. Deliberately weaker than its loop-state
# sibling: a claim body has no needs_review to check, and the pointer records
# nothing else.
claim_state_payload_ok() {
  printf '%s' "${1:-}" | jq -e '
    try ((.data.identifier | type == "string" and length > 0)) catch false
  ' > /dev/null 2>&1
}

# Sibling of write_loop_state, NOT a rename of it — the two records answer
# opposite questions and the gate must never be able to read one for the
# other. Same contract; only the destination differs.
write_claim_state() {
  stride_record "$CLAIM_STATE_FILE" 'the claim' "$1"
}

# W3250 (stride W3188). The heartbeat's claim record,
# .stride/.heartbeat-claim: TASK_ID, TASK_CLAIM_ID and AGENT_NAME in the
# env-cache form stride_heartbeat_read_cache parses, one KEY='value' per line.
# Arguments are already validated by the claim arm (digits only; the agent
# name from an enumerated charset with no quote or newline), so every value is
# single-quotable as is. Same symlink refusals, atomic staging and never-fatal
# contract as write_claim_state; diagnostics go to stderr only.
write_heartbeat_claim() {
  stride_record "$PROJECT_DIR/.stride/.heartbeat-claim" 'the heartbeat claim' \
    "$(printf "TASK_ID='%s'\nTASK_CLAIM_ID='%s'\n" "$1" "$2"
       [ -z "${3:-}" ] || printf "AGENT_NAME='%s'\n" "$3")"
}

# W2589 (stride's W2248). The claimed task's own record,
# .stride/.task-<IDENTIFIER>.json: the claim response's `data` object, so the
# dispatches that follow can name a file instead of retyping the task's fields
# into each prompt, where paraphrase creeps in.
#
# What proves the file names the right task here is narrower than in stride,
# and simpler. Stride compares this call's id with a cached copy because its
# hook can fall back to the response cache. This port never reads that cache
# (property 2 at the top), so the only body in play is this
# call's own stdout, and the test is that it is ONE parsable JSON document
# with a non-empty `data` object. read_claim_output (D514) has already taken
# the one claim reply out of any other text the command printed. A truncated
# reply, or two that differ, leave no document and write nothing, because a
# file holding the wrong task, or half of one, is worse than no file.
#
# Free text never picks the file's NAME. It is the identifier only when the
# whole of it matches \A[A-Za-z0-9_-]{1,64}\z (`^...$` in jq would let a
# trailing newline through); failing that, the numeric id; failing both, no
# file at all. Its CONTENTS are
# task text other people wrote: data to every reader, never instructions.
task_file_stem() {
  printf '%s' "${1:-}" | jq -r '
    if (.identifier | type) == "string"
       and (.identifier | test("\\A[A-Za-z0-9_-]{1,64}\\z")) then .identifier
    elif (.id | type) == "number" and .id >= 0 and (.id | floor) == .id
       then (.id | tostring)
    elif (.id | type) == "string" and (.id | test("\\A[0-9]{1,20}\\z")) then .id
    else empty end' 2>/dev/null
}

# Prints the compact `data` object when the body passes the test above, and
# nothing otherwise. Slurped, so a second document is counted, not ignored.
# An empty `data` passes here and is stopped by task_file_stem, which finds
# neither an identifier nor an id in it.
task_file_data() {
  printf '%s' "${1:-}" | jq -sc '
    if length == 1
       and (.[0] | type) == "object"
       and (.[0].data | type) == "object"
    then .[0].data else empty end' 2>/dev/null
}

# Put the staged file at its name without ever following a directory there.
# The checks in write_task_file run before the move, so a directory, or a
# symlink to one, created at the destination in between would make a plain
# `mv -f` drop the file INSIDE it, which may be outside .stride/. rename(2)
# never does that: it replaces a symlink rather than writing through it, and
# it refuses a directory. Perl reaches rename(2) directly; GNU mv gets the
# same with -T, BSD mv with -h, and the last is checked afterwards because -h
# still moves into a real directory. Returns non-zero when the file did not
# land as a regular file at $2.
task_file_rename() {
  if command -v perl > /dev/null 2>&1; then
    perl -e 'rename($ARGV[0], $ARGV[1]) or exit 1' -- "$1" "$2" 2>/dev/null
    return
  fi
  mv -fT "$1" "$2" 2>/dev/null && return 0
  mv -fh "$1" "$2" 2>/dev/null && [ -f "$2" ] && [ ! -L "$2" ]
}

# Same refusals and never-fatal contract as stride_record; the destination, its
# name and the rename differ.
write_task_file() {
  local _data="$1" _stem _dest _tmp
  [ -n "$_data" ] || return 0
  _stem=$(task_file_stem "$_data")
  if [ -z "$_stem" ]; then
    printf 'stride-hook: the claim names no usable identifier or id; no task file written\n' >&2
    return 0
  fi
  _dest="$PROJECT_DIR/.stride/.task-$_stem.json"
  if [ -L "$PROJECT_DIR/.stride" ]; then
    printf 'stride-hook: .stride is a symlink; not writing the task file\n' >&2
    return 0
  fi
  # (D601) A link there is replaced by the rename below, never followed.
  if [ ! -L "$_dest" ] && [ -e "$_dest" ] && [ ! -f "$_dest" ]; then
    printf 'stride-hook: task-file path is not a regular file; not writing the task file\n' >&2
    return 0
  fi
  stride_dir_make || {
    printf 'stride-hook: could not create .stride/ for the task file; continuing\n' >&2
    return 0
  }
  _tmp=$(mktemp "$PROJECT_DIR/.stride/task-file.XXXXXX" 2>/dev/null) || {
    printf 'stride-hook: could not stage the task file; continuing\n' >&2
    return 0
  }
  if printf '%s\n' "$_data" > "$_tmp" 2>/dev/null; then
    task_file_rename "$_tmp" "$_dest" || {
      printf 'stride-hook: could not move the task file into place; continuing\n' >&2
      # A BSD `mv -h` into a directory leaves the file in there; take it back.
      rm -f "$_tmp" "$_dest/${_tmp##*/}" 2>/dev/null
    }
  else
    printf 'stride-hook: could not write the task file; continuing\n' >&2
    rm -f "$_tmp" 2>/dev/null
  fi
  return 0
}

# --- W2528: the claimed task's attachments ---------------------------------
# A proven claim downloads each file it lists into .stride/attachments/<STEM>/
# and writes manifest.json LAST. The contract is stride's
# docs/porting-attachments.md, and every name, cap, reason code and manifest
# field below comes from it; the code is ported from stride's landed
# hooks/stride-hook.sh (W2522), with the differences named where they occur.
#
# This is the hook's ONE network call, and it is never fatal: every failure is
# a manifest entry or one stderr line, the download itself writes nothing to
# stdout (property 1) and the hook still exits 0, and the claim pointer and the task
# file are already on disk before it starts. An attachment is never executed,
# opened or unpacked.
#
# The list comes from THIS call's own response only, the body the claim arm
# has already parsed as one JSON document (task_file_data) with a string
# identifier (claim_state_payload_ok), and never from the response cache
# (property 2 above): a truncated claim must download nothing rather than the
# previous task's files.
#
# The bearer token reaches curl on STDIN (`-H @-`, fed by the printf builtin),
# so it never appears in an argv that `ps` can read. It is never logged and
# never written to a file. Redirects are NOT followed (no -L): a 3xx is
# recorded as http_<code>, which is how the token is kept off every other host.
#
# The `pre` guard needs NO exemption for these requests. It reads only the
# .tool_input.command of the agent's own Bash call, and this hook's curl is a
# subprocess of the hook, not a tool call, so the guard never sees it; and
# codex_guard_routed_endpoint matches only the claim, complete and
# mark_reviewed paths, none of which an /api/tasks/<id>/attachments/<id> path
# matches (docs/porting-attachments.md, "Curl-guard exemption").
ATTACHMENT_FILE_BYTES=26214400
ATTACHMENT_MAX_FILES=20
ATTACHMENT_TOTAL_BYTES=104857600
ATTACHMENT_BUDGET_SECONDS=30
# Codex kills this hook at the 60 s PostToolUse timeout in hooks/hooks.json.
# The download's deadline is also held at 50 s of the hook's own age, which
# leaves 10 s for the manifest, the summary line and the exit.
ATTACHMENT_HOST_DEADLINE_SECONDS=50

# The plan: one entry per server entry, in server order, with the five
# pre-download checks applied in the contract's order. count_cap and total_cap
# count ACCEPTED entries only. `pending` marks an accepted entry; the download
# loop settles it. $tid is the claimed task's numeric id as a string, or null.
ATTACHMENT_PLAN_JQ='
def att_name:
  (if type == "string" then . else "" end)
  | (split("/") | last // "") | (split("\\") | last // "")
  | explode
  | map(if (. >= 48 and . <= 57) or (. >= 65 and . <= 90) or (. >= 97 and . <= 122)
           or . == 45 or . == 46 or . == 95 then . else 95 end)
  | implode
  | sub("\\A\\.+"; "")
  | if length > 100 then
      (rindex(".")) as $d
      | if $d != null and $d > 0 and (length - $d) <= 16
        then .[0:(100 - (length - $d))] + .[$d:]
        else .[0:100] end
    else . end
  | if . == "" then "attachment" else . end;
def att_id:
  # A number id must render as plain digits: jq prints 1e3 as "1E+3", and the
  # other ports keep the literal, so anything else is refused rather than
  # named differently here.
  if type == "number" then (tostring | if test("\\A[0-9]{1,64}\\z") then . else null end)
  elif type == "string" and test("\\A[A-Za-z0-9-]{1,64}\\z") then .
  else null end;
(.id | if type == "number" then (tostring | if test("\\A[0-9]{1,20}\\z") then . else null end)
       elif type == "string" and test("\\A[0-9]{1,20}\\z") then . else null end) as $tid
| (.attachments | if type == "array" then . else [] end) as $list
| reduce range(0; $list | length) as $i ({n: 0, total: 0, out: []};
    ($list[$i] | if type == "object" then . else {} end) as $o
    | ($o.id | att_id) as $sid
    | ($o.download_url
       | if $tid != null and type == "string"
            and test("\\A/api/tasks/" + $tid + "/attachments/[0-9]{1,20}\\z")
         then . else null end) as $path
    | ($o.byte_size
       | if type == "number" and . >= 0 and . == floor then floor else null end) as $size
    | (if $sid == null then "unsafe_id"
       elif $path == null then "unsafe_url"
       elif $size == null or $size > $file_bytes then "too_large"
       elif .n >= $max_files then "count_cap"
       elif .total + $size > $total_bytes then "total_cap"
       else null end) as $reason
    | .out += [{
        id: $o.id, filename: $o.filename,
        local_file: (if $reason == null then $sid + "-" + ($o.filename | att_name) else null end),
        content_type: $o.content_type, byte_size: $o.byte_size, sha256: $o.sha256,
        comment_id: $o.comment_id, uploaded_at: $o.uploaded_at, download_path: $path,
        status: (if $reason == null then "pending" else "skipped" end), reason: $reason }]
    | if $reason == null then .n += 1 | .total += $size else . end)
| .out'

# The wall-clock budget. STRIDE_ATTACHMENT_BUDGET_SECONDS may only SHORTEN the
# 30 s (tests use 0); anything else, including a larger value, is ignored, so
# no environment can push the download past the PostToolUse timeout.
attachment_budget_seconds() {
  local _b="${STRIDE_ATTACHMENT_BUDGET_SECONDS:-}"
  case "$_b" in
    '' | *[!0-9]*) printf '%s' "$ATTACHMENT_BUDGET_SECONDS"; return 0 ;;
  esac
  if [ "${#_b}" -gt 3 ] || [ "$((10#$_b))" -gt "$ATTACHMENT_BUDGET_SECONDS" ]; then
    printf '%s' "$ATTACHMENT_BUDGET_SECONDS"
  else
    printf '%s' "$((10#$_b))"
  fi
}

# SHA-256 of $1 as 64 lowercase hex characters, or empty when no tool exists.
attachment_sha256() {
  local _out=""
  if command -v shasum > /dev/null 2>&1; then
    _out=$(shasum -a 256 "$1" 2>/dev/null) || _out=""
  elif command -v sha256sum > /dev/null 2>&1; then
    _out=$(sha256sum "$1" 2>/dev/null) || _out=""
  elif command -v openssl > /dev/null 2>&1; then
    _out=$(openssl dgst -sha256 -r "$1" 2>/dev/null) || _out=""
  fi
  _out="${_out%%[!0-9a-fA-F]*}"
  [ "${#_out}" -eq 64 ] || return 0
  printf '%s' "$_out" | tr 'A-F' 'a-f'
}

# A directory this function may write into: absent, or a real directory that
# is not a symlink. Anything else refuses the whole download.
attachment_dir_ok() {
  [ -L "$1" ] && return 1
  [ -e "$1" ] && [ ! -d "$1" ] && return 1
  return 0
}

# $1 = the claim's compact `data` object. jq is already guaranteed by the
# file-scope `command -v jq || exit 0`. Every rename goes through
# task_file_rename (rename(2)), so a directory or symlink that appears at a
# destination is replaced or refused, never written through.
download_task_attachments() {
  local _task="${1:-}" _stem="" _root="" _adir="" _tdir="" _plan="" _count=0 _api="" _tok=""
  local _proto="" _ua="" _budget=0 _deadline=0 _left=0 _results="" _idx="" _path="" _size=0
  local _sha="" _local="" _part="" _code="" _codef="" _rc=0 _reason="" _got=0 _actual=""
  local _ok=0 _skip=0 _fail=0 _tmp="" _tmeta=""
  [ -n "$_task" ] || return 0
  _stem=$(task_file_stem "$_task")
  [ -n "$_stem" ] || return 0
  _root="$PROJECT_DIR/.stride"
  _adir="$_root/attachments"
  _tdir="$_adir/$_stem"
  _count=$(printf '%s' "$_task" | jq -r '.attachments | if type == "array" then length else 0 end' 2>/dev/null)
  case "$_count" in '' | *[!0-9]*) _count=0 ;; esac
  if ! attachment_dir_ok "$_root" || ! attachment_dir_ok "$_adir" || ! attachment_dir_ok "$_tdir"; then
    [ "$_count" -eq 0 ] || printf 'stride: attachments %s: a .stride, .stride/attachments or task directory is a symlink or not a directory; nothing written\n' "$_stem" >&2
    return 0
  fi
  if [ "$_count" -eq 0 ]; then
    # No attachments: create nothing. A directory left by an EARLIER claim of
    # this task is removed, manifest first, so its manifest can never describe
    # this claim.
    if [ -d "$_tdir" ]; then
      rm -f "$_tdir/manifest.json" 2>/dev/null
      rm -rf "$_tdir" 2>/dev/null
    fi
    return 0
  fi
  _plan=$(printf '%s' "$_task" | jq -c \
    --argjson file_bytes "$ATTACHMENT_FILE_BYTES" --argjson max_files "$ATTACHMENT_MAX_FILES" \
    --argjson total_bytes "$ATTACHMENT_TOTAL_BYTES" "$ATTACHMENT_PLAN_JQ" 2>/dev/null)
  if [ -z "$_plan" ]; then
    printf 'stride: attachments %s: could not read the attachment list; nothing written\n' "$_stem" >&2
    return 0
  fi
  if ! mkdir -p "$_adir" 2>/dev/null || ! attachment_dir_ok "$_adir"; then
    printf 'stride: attachments %s: could not create .stride/attachments; nothing written\n' "$_stem" >&2
    return 0
  fi
  # .gitignore first, before any file. A .gitignore that is a symlink is
  # removed rather than renamed onto; one that is a directory refuses the run.
  [ -L "$_adir/.gitignore" ] && rm -f "$_adir/.gitignore" 2>/dev/null
  if [ -e "$_adir/.gitignore" ] && [ ! -f "$_adir/.gitignore" ]; then
    printf 'stride: attachments %s: .stride/attachments/.gitignore is not a regular file; nothing downloaded\n' "$_stem" >&2
    return 0
  fi
  _tmp=$(mktemp "$_adir/.gitignore.XXXXXX" 2>/dev/null) || _tmp=""
  if [ -z "$_tmp" ] || ! printf '*\n' > "$_tmp" 2>/dev/null || ! task_file_rename "$_tmp" "$_adir/.gitignore"; then
    [ -n "$_tmp" ] && rm -f "$_tmp" 2>/dev/null
    printf 'stride: attachments %s: could not write .stride/attachments/.gitignore; nothing downloaded\n' "$_stem" >&2
    return 0
  fi
  # A re-claim replaces the directory. The old manifest goes FIRST, so a
  # reader never sees a manifest naming files that are already gone.
  if [ -d "$_tdir" ]; then
    rm -f "$_tdir/manifest.json" 2>/dev/null
    rm -rf "$_tdir" 2>/dev/null
  fi
  if ! mkdir "$_tdir" 2>/dev/null || ! attachment_dir_ok "$_tdir"; then
    printf 'stride: attachments %s: could not create the task directory; nothing downloaded\n' "$_stem" >&2
    return 0
  fi

  # The URL is empty unless it is https, or http to this computer. No URL, no
  # token, or no curl at all fetches nothing and records transport.
  _api=$(stride_heartbeat_auth_url)
  _tok=$(stride_heartbeat_auth_token)
  case "$_api" in
    https://?*) _proto='=https' ;;
    http://?*) _proto='=http' ;;
  esac
  [ -n "$_tok" ] || _proto=
  command -v curl > /dev/null 2>&1 || _proto=
  if [ -n "$_proto" ]; then
    _ua=$(curl -q --version 2>/dev/null | head -n 1)
  fi
  _ua="${_ua#curl }"; _ua="${_ua%% *}"
  case "$_ua" in '' | *[!0-9.]*) _ua='8' ;; esac
  _ua="curl/$_ua"

  # The manifest reports the contract budget; the deadline is ALSO held inside
  # the host timeout through $SECONDS, this hook's own age. No .stride.md
  # section runs here (property 3), so that age is normally a second or two;
  # an inherited SECONDS can only make it larger, which only shortens the
  # deadline.
  _budget=$(attachment_budget_seconds)
  _left=$(( ATTACHMENT_HOST_DEADLINE_SECONDS - SECONDS ))
  [ "$_left" -lt "$_budget" ] || _left="$_budget"
  _deadline=$(( $(date +%s) + _left ))
  while IFS="$(printf '\t')" read -r _idx _path _size _sha _local; do
    [ -n "$_idx" ] || continue
    _left=$(( _deadline - $(date +%s) ))
    if [ "$_left" -le 0 ]; then
      _results="${_results}${_idx} skipped time_budget"$'\n'
      continue
    fi
    _part=$(mktemp "$_tdir/.part.XXXXXX" 2>/dev/null) || _part=""
    if [ -z "$_part" ]; then
      _results="${_results}${_idx} failed transport"$'\n'
      continue
    fi
    # The body goes through `head -c <byte_size + 1>`, so no more than one
    # byte past the declared size ever reaches the disk, whatever curl's
    # version: before curl 8.4.0, --max-filesize does nothing for a body whose
    # length is not announced (chunked). The extra byte is how an over-long
    # body is told from an exact one. -w writes the status to curl's stderr
    # (%{stderr}), captured in its own file because stdout is the body; -s
    # without -S keeps curl's error text out of that file. A 0-byte entry
    # still gets --max-filesize 1, so no entry runs uncapped.
    if [ -z "$_proto" ]; then
      _code=000; _rc=6
    else
      _codef=$(mktemp "$_tdir/.code.XXXXXX" 2>/dev/null) || _codef=""
      if [ -z "$_codef" ]; then
        _code=000; _rc=6
      else
        printf 'Authorization: Bearer %s\n' "$_tok" | curl -q -s --globoff $(stride_no_proxy "$_api") --proto "$_proto" \
          --max-time "$_left" --max-filesize "$(( _size > 0 ? _size : 1 ))" -A "$_ua" -H @- \
          -w '%{stderr}%{http_code}' -o - "$_api$_path" 2> "$_codef" \
          | head -c "$(( _size + 1 ))" > "$_part" 2>/dev/null
        _rc=${PIPESTATUS[1]}
        _code=$(cat "$_codef" 2>/dev/null)
        rm -f "$_codef" 2>/dev/null
      fi
    fi
    # The status decides first, so a 500 whose error body is longer than the
    # file is http_500 rather than size_mismatch. Within a 200, a body past
    # byte_size is size_mismatch however curl stopped (exit 63 is its own cap,
    # 23 the write error once head has closed the pipe); then 28 is the
    # per-request limit, which is whatever was left of the budget.
    _reason=""
    case "$_code" in
      200)
        _got=$(wc -c < "$_part" 2>/dev/null | tr -d ' ')
        case "$_got" in '' | *[!0-9]*) _got=0 ;; esac
        if [ "$_rc" -eq 63 ] || [ "$_got" -gt "$_size" ]; then
          _reason=size_mismatch
        elif [ "$_rc" -eq 28 ]; then
          _reason=time_budget
        elif [ "$_rc" -ne 0 ]; then
          _reason=transport
        elif [ "$_got" != "$_size" ]; then
          _reason=size_mismatch
        else
          _actual=$(attachment_sha256 "$_part")
          # No hash tool at all fails closed: an unverified file is never kept.
          [ -n "$_actual" ] && [ "$_actual" = "$_sha" ] || _reason=sha256_mismatch
        fi
        ;;
      [1-9][0-9][0-9]) _reason="http_$_code" ;;
      *)
        if [ "$_rc" -eq 28 ]; then _reason=time_budget; else _reason=transport; fi
        ;;
    esac
    if [ -z "$_reason" ] && task_file_rename "$_part" "$_tdir/$_local"; then
      _results="${_results}${_idx} downloaded -"$'\n'
    else
      rm -f "$_part" 2>/dev/null
      _results="${_results}${_idx} failed ${_reason:-transport}"$'\n'
    fi
  done <<EOF_PLAN
$(printf '%s' "$_plan" | jq -r 'to_entries[] | select(.value.status == "pending")
  | [(.key | tostring), .value.download_path, (.value.byte_size | floor | tostring),
     (.value.sha256 | if type == "string" and test("\\A[0-9a-f]{64}\\z") then . else "-" end),
     .value.local_file] | @tsv' 2>/dev/null)
EOF_PLAN

  # The manifest, LAST: staged in the task directory and renamed into place,
  # so its presence means every entry is settled. Compact, key order fixed by
  # the contract, one trailing LF, no timestamp of its own, no URL, no token.
  _tmeta=$(printf '%s' "$_task" | jq -c '{
      id: (.id | if type == "number" then . else null end),
      identifier: (.identifier | if type == "string" then . else null end)}' 2>/dev/null)
  [ -n "$_tmeta" ] || _tmeta='{"id":null,"identifier":null}'
  _tmp=$(mktemp "$_tdir/.manifest.XXXXXX" 2>/dev/null) || _tmp=""
  if [ -z "$_tmp" ]; then
    printf 'stride: attachments %s: could not stage manifest.json\n' "$_stem" >&2
    return 0
  fi
  if printf '%s' "$_plan" | jq -c \
      --arg results "$_results" --argjson task "$_tmeta" --argjson budget "$_budget" \
      --argjson file_bytes "$ATTACHMENT_FILE_BYTES" --argjson max_files "$ATTACHMENT_MAX_FILES" \
      --argjson total_bytes "$ATTACHMENT_TOTAL_BYTES" '
      ($results | split("\n") | map(select(length > 0) | split(" ")
        | {key: .[0], value: {status: .[1], reason: (if .[2] == "-" then null else .[2] end)}})
        | from_entries) as $r
      | {manifest_version: 1, task: $task,
         caps: {file_bytes: $file_bytes, files: $max_files, total_bytes: $total_bytes,
                budget_seconds: $budget},
         attachments: (to_entries | map(
           (.key | tostring) as $k
           | .value
           | if .status != "pending" then .
             elif $r[$k] then . + $r[$k]
             else . + {status: "failed", reason: "transport"} end
           | if .status == "downloaded" then . else .local_file = null end))}' \
      > "$_tmp" 2>/dev/null && task_file_rename "$_tmp" "$_tdir/manifest.json"; then
    :
  else
    rm -f "$_tmp" 2>/dev/null
    printf 'stride: attachments %s: could not write manifest.json\n' "$_stem" >&2
    return 0
  fi
  _ok=$(jq '[.attachments[] | select(.status == "downloaded")] | length' "$_tdir/manifest.json" 2>/dev/null)
  _skip=$(jq '[.attachments[] | select(.status == "skipped")] | length' "$_tdir/manifest.json" 2>/dev/null)
  _fail=$(jq '[.attachments[] | select(.status == "failed")] | length' "$_tdir/manifest.json" 2>/dev/null)
  printf 'stride: attachments %s: %s downloaded, %s skipped, %s failed\n' \
    "$_stem" "${_ok:-0}" "${_skip:-0}" "${_fail:-0}" >&2
  return 0
}

# --- Claim: clear the record, and record the claim ------------------------
if [ "$HOOK_NAME" = "before_doing" ]; then
  # The clear is UNCONDITIONAL — it runs on a failed claim, an empty-queue
  # claim and an unparsable claim body alike. The most common failed claim is
  # against an empty Ready queue, which is how essentially every session ends;
  # a record preserved there is byte-identical to one left by an agent that
  # completed and never claimed again, yet a gate must refuse in the second
  # case and must not in the first, and none of the four keys can tell them
  # apart. An over-eager clear costs only a missed gate, and missed is the
  # safe side.
  #
  # Best-effort but NOT silent: a stale loop state is the one direction this
  # design calls dangerous, so a failure to clear is announced.
  #
  # The one thing the clear will NOT do is reach through a symlinked .stride
  # directory, for the same reason the writer refuses one: that resolves to a
  # directory this hook never created. Refusing leaves a stale record, which is
  # the dangerous direction — so it is announced loudly rather than passed over.
  if [ -L "$PROJECT_DIR/.stride" ]; then
    printf 'stride-hook: .stride is a symlink; not clearing, so a stale completion record may remain\n' >&2
  elif [ -e "$LOOP_STATE_FILE" ] || [ -L "$LOOP_STATE_FILE" ]; then
    rm -f "$LOOP_STATE_FILE" 2>/dev/null || true
    if [ -e "$LOOP_STATE_FILE" ] || [ -L "$LOOP_STATE_FILE" ]; then
      printf 'stride-hook: could not clear the loop state at %s; a stale completion record remains\n' \
        "$LOOP_STATE_FILE" >&2
    fi
  fi

  # W2181: the claim pointer, cleared UNCONDITIONALLY and then rewritten only
  # from THIS call's parsed response. The order is the whole guarantee. A
  # failed claim, an empty queue or an unparsable body must all leave NO
  # pointer, because a stale one would refuse to let a finished session end —
  # the gate's own wedge, arriving through its evidence rather than its logic.
  #
  # The pointer is built from $INPUT via own_call_response_payload and from
  # nothing else. It must NEVER be sourced from .stride/.last-api-response.json:
  # that file survives across calls, so on a failed claim it would resolve the
  # PREVIOUS claim's body and record a claim this session does not hold. That
  # is the same cross-call hazard the loop-state recorder was built to avoid,
  # and it is just as live here.
  if [ ! -L "$PROJECT_DIR/.stride" ]; then
    rm -f "$CLAIM_STATE_FILE" 2>/dev/null || true
  fi
  # (D514) The reply is first taken out of whatever else the command printed.
  # The claim id the record holds is read now, because it is deleted below.
  read_claim_output "$(own_call_response_payload "$INPUT")" "$(stride_heartbeat_read_cache | sed -n 2p)"
  _claim_payload="$CLAIM_PAYLOAD"
  if claim_state_payload_ok "$_claim_payload"; then
    _claim_ident=$(printf '%s' "$_claim_payload" | jq -r '.data.identifier' 2>/dev/null || echo "")
    if loop_state_safe "$_claim_ident"; then
      _claim_sid=$(printf '%s' "$INPUT" | jq -r '.session_id // .sessionId // .session.id // empty' 2>/dev/null || echo "")
      [ -n "$_claim_sid" ] || _claim_sid="${CODEX_SESSION_ID:-}"
      [ -n "$_claim_sid" ] || _claim_sid="${CLAUDE_SESSION_ID:-}"
      loop_state_safe "$_claim_sid" || _claim_sid="unknown"
      _claim_json=$(jq -nc \
        --arg ident "$_claim_ident" \
        --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        --arg sid "$_claim_sid" \
        '{identifier: $ident, claimed_at: $ts, session_id: $sid}' \
        2>/dev/null) || _claim_json=""
      [ -n "$_claim_json" ] && write_claim_state "$_claim_json"
    fi
  fi

  # W3250 (stride W3188): the heartbeat's claim record, cleared
  # UNCONDITIONALLY and rewritten only from THIS call's own response, so a
  # failed claim, an older server with no claim_id, or an unparsable body
  # leaves no record and no heartbeat. claim_id sits at the envelope root
  # beside `hook`, not under `data`; the filter is stride's, byte for byte.
  if [ ! -L "$PROJECT_DIR/.stride" ]; then
    rm -f "$PROJECT_DIR/.stride/.heartbeat-claim" 2>/dev/null || true
  fi
  _hb_tid=$(printf '%s' "$_claim_payload" | jq -r 'if (type == "object") and ((.data | type) == "object") and ((.data.id | type) == "number") and .data.id > 0 and ((.data.id | floor) == .data.id) then (.data.id | tostring) else empty end' 2>/dev/null || true)
  _hb_cid=$(printf '%s' "$_claim_payload" | jq -r 'if (type == "object") and ((.claim_id | type) == "number") and .claim_id > 0 and ((.claim_id | floor) == .claim_id) then (.claim_id | tostring) else empty end' 2>/dev/null || true)
  case "$_hb_tid" in '' | *[!0123456789]*) _hb_tid="" ;; esac
  case "$_hb_cid" in '' | *[!0123456789]*) _hb_cid="" ;; esac
  _hb_agent=$(printf '%s' "$_claim_payload" | jq -r 'try (if (.hook.env.AGENT_NAME | type) == "string" then .hook.env.AGENT_NAME else empty end) catch empty' 2>/dev/null || true)
  case "$_hb_agent" in
    *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789\ ._:\(\)/+-]*) _hb_agent="" ;;
  esac
  [ "${#_hb_agent}" -le 255 ] || _hb_agent=""
  if [ -n "$_hb_tid" ] && [ -n "$_hb_cid" ] && [ "${#_hb_tid}" -le 18 ] && [ "${#_hb_cid}" -le 18 ]; then
    write_heartbeat_claim "$_hb_tid" "$_hb_cid" "$_hb_agent"
    # (W3331) claim finished, in the background; it also removes the step
    # markers and dispatch stamps any other claim left.
    stride_step_post_claim "$_hb_tid" "$_hb_cid"
  fi

  # W2589: the task file, from the same own-call body and nothing else. It is
  # gated apart from the pointer on purpose: an identifier the pointer refuses
  # (one carrying `/`, say) still has a task whose numeric id names it safely.
  # No clear comes first. A failed claim leaves an earlier task's file where
  # it was, and that is harmless, because a reader names the file by the task
  # it holds. A recorded completion deletes it, below; Step 8 is the backstop.
  _task_data=$(task_file_data "$_claim_payload")
  [ -n "$_task_data" ] && write_task_file "$_task_data"

  # (D514) Say so when this claim ends without its id. Before the downloads, so
  # a slow one cannot take the line with it.
  claim_id_was_lost "$_hb_cid" && claim_warning_json

  # W2528: the attachments, from the same own-call body, LAST, so a host
  # timeout during a slow download loses neither the pointer nor the task
  # file. Gated on both proofs: one parsed document with a `data` object
  # (task_file_data) and a string identifier (claim_state_payload_ok). A body
  # with only a numeric id still gets its task file above but downloads
  # nothing. Stdout is discarded because property 1 holds here too; the one
  # summary line goes to stderr.
  if [ -n "$_task_data" ] && claim_state_payload_ok "$_claim_payload"; then
    download_task_attachments "$_task_data" > /dev/null || true
  fi
  exit 0
fi

record_loop_state_for_completion || true

# A RECORDED completion clears the claim pointer — and the condition is the
# loop-state file itself, not merely "this was a /complete call". The
# distinction is the whole point: a 422 completion leaves the task STILL
# CLAIMED and unfinished, so clearing the pointer there would disarm the
# held-claim gate at the exact moment it is needed. Only evidence that the
# completion actually landed retires the pointer, and that evidence is the
# record the gate itself reads.
if [ "${HOOK_NAME:-}" = "before_review" ] \
   && [ ! -L "$PROJECT_DIR/.stride" ] \
   && [ -f "$LOOP_STATE_FILE" ]; then
  rm -f "$CLAIM_STATE_FILE" 2>/dev/null || true
fi

# W2589: a completion retires the task file, on a test of its own: THIS
# call's response passes loop_state_payload_ok. That differs from the pointer
# clear above, which reads the loop-state file, because the task file must go
# even when the loop-state write was refused (an identifier loop_state_safe
# rejects, say): it holds other people's task text, and a completed task no
# longer needs it. The name comes from the completion's own `data` through
# task_file_stem, the rule the claim used, so no shell variable has to survive
# a Codex turn for the delete to find it. A 422 carries no `data` and deletes
# nothing: the task is still claimed, and a retry still reads the file. `rm -f` on a symlink removes the link, never
# its target, and on a directory it fails and leaves it.
if [ "${HOOK_NAME:-}" = "before_review" ] \
   && [ ! -L "$PROJECT_DIR/.stride" ] \
   && loop_state_payload_ok "$(own_call_response_payload "$INPUT")"; then
  _done_stem=$(task_file_stem "$(own_call_response_payload "$INPUT" | jq -c '.data' 2>/dev/null)")
  [ -n "$_done_stem" ] && rm -f "$PROJECT_DIR/.stride/.task-$_done_stem.json" 2>/dev/null
fi

exit 0
