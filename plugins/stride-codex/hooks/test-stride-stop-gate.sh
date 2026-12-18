#!/usr/bin/env bash
# test-stride-stop-gate.sh — tests for terminal state 5 of stride-stop-gate
# (W3007, ported from stride's W3002 by way of stride-gemini's W3006): the stop
# is permitted while continuous mode is waiting for work.
#
# The older stop-gate behaviour is covered by the stop-gate groups of
# test-stride-hook.sh. This suite covers only the waiting record,
# .stride/.continuous-waiting, and how it meets the session-scoped mode file
# and today's rules.
#
# This port ships bash only, so every case runs against stride-stop-gate.sh
# alone. On Codex CLI a refusal is a {"decision":"block",...} document on
# stdout at exit 0, and a permit is silence on stdout with an optional
# "permitting the session end — <why>" note on stderr. The gate talks to a
# local python3 HTTP stub on 127.0.0.1, so the "claimable task" and "claim
# still held" blocks are real blocks, not a network failure that happens to
# permit.
#
# Run: bash hooks/test-stride-stop-gate.sh

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
GATE_SH="$SCRIPT_DIR/stride-stop-gate.sh"

# Hermetic: nothing inherited may steer the gate under test.
unset CLAUDE_SESSION_ID CLAUDE_PROJECT_DIR CODEX_SESSION_ID CODEX_PROJECT_DIR \
  STRIDE_ALLOW_STOP STRIDE_STOP_GATE_MAX_BLOCKS

for _need in jq python3; do
  command -v "$_need" > /dev/null 2>&1 || { echo "FATAL: $_need is required" >&2; exit 1; }
done

PASS=0
FAIL=0
RED=$(printf '\033[31m')
GREEN=$(printf '\033[32m')
RESET=$(printf '\033[0m')

pass() { echo "${GREEN}PASS${RESET} $1"; PASS=$((PASS+1)); }
fail() { echo "${RED}FAIL${RESET} $1"; FAIL=$((FAIL+1)); }

assert_eq() {
  if [ "$2" = "$3" ]; then pass "$1 ($3)"; else fail "$1 (expected '$2', got '$3')"; fi
}

TMP_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/test-stride-stop-gate.XXXXXX")
SERVER_PID=""
cleanup() {
  [ -n "$SERVER_PID" ] && { kill "$SERVER_PID" 2>/dev/null; wait "$SERVER_PID" 2>/dev/null; }
  rm -rf "$TMP_ROOT"
}
trap cleanup EXIT

# --- Local API stub ---
# /api/tasks/next answers with a claimable task (W9001), so a completion with
# no waiting permit BLOCKS. /api/tasks/W9000 answers with a live claim, so a
# held claim BLOCKS. Every request is appended to requests.log.
REQ_LOG="$TMP_ROOT/requests.log"
cat > "$TMP_ROOT/server.py" << 'PY'
import http.server, json, sys
log_path, port_path = sys.argv[1], sys.argv[2]
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        with open(log_path, "a") as f:
            f.write(self.path + "\n")
        if self.path.startswith("/api/tasks/next") and "exclude=W4220" in self.path:
            # An over-strict server that refuses exclude= (W3326).
            self.send_response(422); self.end_headers(); return
        if self.path.startswith("/api/tasks/next"):
            body = {"data": {"identifier": "W9001", "needs_review": False}}
        elif self.path.startswith("/api/tasks/W9000"):
            body = {"data": {"identifier": "W9000", "status": "in_progress",
                             "claim_expires_at": "2099-01-01T00:00:00Z",
                             "completed_by_id": None}}
        else:
            self.send_response(404); self.end_headers(); return
        raw = json.dumps(body).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)
    def log_message(self, *a):
        pass
srv = http.server.HTTPServer(("127.0.0.1", 0), H)
with open(port_path, "w") as f:
    f.write(str(srv.server_address[1]))
srv.serve_forever()
PY
python3 -I "$TMP_ROOT/server.py" "$REQ_LOG" "$TMP_ROOT/port" &
SERVER_PID=$!
for _i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
  [ -s "$TMP_ROOT/port" ] && break
  sleep 0.2
done
[ -s "$TMP_ROOT/port" ] || { echo "FATAL: the API stub did not start" >&2; exit 1; }
API_URL="http://127.0.0.1:$(cat "$TMP_ROOT/port")"

NOW=$(date -u +%s)
SID="sess-A"

# --- Fixtures ---
new_project() {
  PROJ=$(mktemp -d "$TMP_ROOT/proj.XXXXXX")
  mkdir -p "$PROJ/.stride"
  # A FAKE token — never the real file.
  printf '# auth\n- **API URL:** `%s`\n- **API Token:** `stride_test_fake_token`\n' \
    "$API_URL" > "$PROJ/.stride_auth.md"
}
mode_file() {   # <session-id>
  printf '{"session_id":"%s","started_at":"2026-12-02T00:00:00Z","source":"command"}\n' "$1" \
    > "$PROJ/.stride/.continuous-mode"
}
waiting_raw() { printf '%s\n' "$1" > "$PROJ/.stride/.continuous-waiting"; }
waiting() {     # <session-id> <mode> [epoch]
  waiting_raw "$(printf '{"session_id":"%s","mode":"%s","recorded_at_epoch":%s}' "$1" "$2" "${3:-$NOW}")"
}
completed() {   # the last lifecycle event was a completion (needs_review false)
  printf '{"identifier":"W8999","needs_review":false,"completed_at":"2026-12-02T00:00:00Z","session_id":"s"}\n' \
    > "$PROJ/.stride/.loop-state.json"
}
held_claim() {  # the claim pointer says this session holds W9000, and no loop state
  rm -f "$PROJ/.stride/.loop-state.json"
  printf '{"identifier":"W9000"}\n' > "$PROJ/.stride/.claim-state.json"
}

# verdict <stdout> <stderr> <rc> — one word naming the gate's decision.
verdict() {
  if [ "$3" = "0" ] && [ -n "$1" ]; then
    if [ "$(printf '%s' "$1" | jq -r 'try .decision catch ""' 2>/dev/null)" != "block" ]; then
      printf 'stdout-not-a-block'
      return
    fi
    case "$1" in
      *'still claimed'*) printf 'block-held' ;;
      *'W9001'*) printf 'block-claimable' ;;
      *) printf 'block-other' ;;
    esac
  elif [ "$3" = "0" ]; then
    case "$2" in
      *'skip list'*) printf 'skip-permit' ;;
      *'terminal state 5 '*) printf 'state5' ;;
      *'this stop is unsanctioned'*) printf 'unsanctioned' ;;
      *'terminal state'*) printf 'other-state' ;;
      *) printf 'silent' ;;
    esac
  else
    printf 'rc%s' "$3"
  fi
}

# run_gate <label> <expected-verdict> [payload-session-id] — runs the gate.
# Sets SH_OUT/SH_ERR for extra assertions. A payload session id of `-` sends a
# payload with no session_id at all, so the gate falls back to
# CODEX_SESSION_ID (passed through as GATE_CODEX_SID) and then
# CLAUDE_SESSION_ID (GATE_CLAUDE_SID). GATE_CWD overrides the payload's cwd,
# and GATE_NO_PROJECT_ENV=1 leaves CODEX_PROJECT_DIR unset so the gate finds
# the root by its own .stride.md walk-up.
run_gate() {
  local label="$1" expected="$2" psid="${3:-$SID}" payload rc v cwd="${GATE_CWD:-$PROJ}"
  if [ "$psid" = "-" ]; then
    payload=$(printf '{"cwd":"%s","hook_event_name":"Stop"}' "$cwd")
  else
    payload=$(printf '{"session_id":"%s","cwd":"%s","hook_event_name":"Stop"}' "$psid" "$cwd")
  fi
  : > "$REQ_LOG"
  if [ "${GATE_NO_PROJECT_ENV:-}" = "1" ]; then
    SH_OUT=$(cd / && printf '%s' "$payload" | CODEX_SESSION_ID="${GATE_CODEX_SID:-}" CLAUDE_SESSION_ID="${GATE_CLAUDE_SID:-}" \
      bash "$GATE_SH" 2> "$TMP_ROOT/sh.err")
  else
    SH_OUT=$(printf '%s' "$payload" | CODEX_SESSION_ID="${GATE_CODEX_SID:-}" CLAUDE_SESSION_ID="${GATE_CLAUDE_SID:-}" \
      CODEX_PROJECT_DIR="$PROJ" bash "$GATE_SH" 2> "$TMP_ROOT/sh.err")
  fi
  rc=$?
  SH_ERR=$(cat "$TMP_ROOT/sh.err")
  v=$(verdict "$SH_OUT" "$SH_ERR" "$rc")
  assert_eq "$label" "$expected" "$v"
}

echo "== Terminal state 5: continuous mode is waiting =="

# 1. Happy path (ready): this session's mode file and waiting record, after a
# completion with a claimable task in Ready. Today that blocks; while waiting
# it must permit, name state 5, and make no API call at all.
new_project; mode_file "$SID"; waiting "$SID" ready; completed
run_gate "permits the stop and names state 5 when this session is waiting" state5
assert_eq "the waiting permit makes no API call" "0" "$(wc -l < "$REQ_LOG" | tr -d ' ')"
case "$SH_OUT$SH_ERR" in
  *claim*) fail "the waiting permit must not suggest a claim" ;;
  *) pass "the waiting permit does not suggest a claim" ;;
esac

# 1b. review mode carries the task id; the gate validates it but never echoes it.
new_project; mode_file "$SID"; completed
waiting_raw "{\"session_id\":\"$SID\",\"mode\":\"review\",\"identifier\":\"W7777\",\"recorded_at_epoch\":$NOW}"
run_gate "review-mode waiting record permits under state 5" state5
case "$SH_OUT$SH_ERR" in
  *W7777*) fail "the gate must not echo the waiting record's identifier" ;;
  *) pass "the gate does not echo the waiting record's identifier" ;;
esac

# 1c. ready mode with an explicit null identifier, and no loop state at all
# (the loop went straight to waiting with nothing claimed).
new_project; mode_file "$SID"
waiting_raw "{\"session_id\":\"$SID\",\"mode\":\"ready\",\"identifier\":null,\"recorded_at_epoch\":$NOW}"
run_gate "waiting with no loop state and no held claim permits under state 5" state5

# 2. Another session's records are ignored: today's rule applies.
new_project; mode_file "sess-B"; waiting "sess-B" ready; completed
run_gate "ignores a waiting record whose state file belongs to another session" block-claimable
new_project; mode_file "$SID"; waiting "sess-B" ready; completed
run_gate "ignores a waiting record from another session under this session's mode file" block-claimable

# 3. Continuous mode off: the waiting record alone changes nothing. Covers the
# edge case of a waiting record left after the user deleted the state file.
new_project; waiting "$SID" ready; completed
run_gate "keeps today's behaviour when continuous mode is off" block-claimable
new_project; waiting "$SID" ready; held_claim
run_gate "a held claim with a waiting record and no mode file still blocks" block-held

# 3b. Both a held claim and a valid waiting record: the held claim wins.
new_project; mode_file "$SID"; waiting "$SID" ready; held_claim
run_gate "a held claim outranks this session's waiting record" block-held

# 4. Malformed records are reported as unsanctioned stops, never a crash.
for _bad in \
  'not json at all' \
  '["a","list"]' \
  "{\"session_id\":\"$SID\",\"mode\":\"sleeping\",\"recorded_at_epoch\":$NOW}" \
  "{\"session_id\":\"$SID\",\"mode\":\"review\",\"recorded_at_epoch\":$NOW}" \
  "{\"session_id\":\"$SID\",\"mode\":\"review\",\"identifier\":\"W1;rm\",\"recorded_at_epoch\":$NOW}" \
  "{\"session_id\":\"$SID\",\"mode\":\"review\",\"identifier\":\"W1\\n\",\"recorded_at_epoch\":$NOW}" \
  "{\"session_id\":\"$SID\",\"mode\":\"ready\",\"recorded_at_epoch\":\"$NOW\"}" \
  "{\"session_id\":\"$SID\",\"mode\":\"ready\",\"recorded_at_epoch\":1.5}" \
  "{\"mode\":\"ready\",\"recorded_at_epoch\":$NOW}"; do
  new_project; mode_file "$SID"; completed; waiting_raw "$_bad"
  run_gate "a waiting record that does not parse is reported as an unsanctioned stop, not a crash: $_bad" unsanctioned
done
case "$SH_ERR" in
  *continuous-waiting*) pass "the unsanctioned report names the waiting record" ;;
  *) fail "the unsanctioned report names the waiting record (got '$SH_ERR')" ;;
esac
new_project; mode_file "$SID"; waiting_raw 'not json'; held_claim
run_gate "a malformed waiting record never overrides a held claim" block-held

# 5. The `unknown` sentinel: honoured only while the waiting record is fresh.
new_project; mode_file unknown; waiting unknown ready; completed
run_gate "unknown session: a fresh waiting record permits under state 5" state5
new_project; mode_file unknown; waiting unknown ready "$((NOW - 1000))"; completed
run_gate "unknown session: a stale waiting record is ignored" block-claimable

# 6. Read-only: the gate never deletes either file, ours or another session's.
new_project; mode_file "sess-B"; waiting "sess-B" ready; completed
run_gate "foreign records (read-only check)" block-claimable
if [ -f "$PROJ/.stride/.continuous-mode" ] && [ -f "$PROJ/.stride/.continuous-waiting" ]; then
  pass "the gate leaves another session's files in place"
else
  fail "the gate leaves another session's files in place"
fi

# 7. Codex port (W3007): with no session_id in the Stop payload, the gate
# reads CODEX_SESSION_ID, then CLAUDE_SESSION_ID, which must match the mode file.
new_project; mode_file "$SID"; waiting "$SID" ready; completed
GATE_CODEX_SID="$SID" run_gate "no payload session_id: CODEX_SESSION_ID matching the mode file permits under state 5" state5 -
new_project; mode_file "$SID"; waiting "$SID" ready; completed
GATE_CODEX_SID="sess-B" run_gate "no payload session_id: a CODEX_SESSION_ID of another session is ignored" block-claimable -
new_project; mode_file "$SID"; waiting "$SID" ready; completed
GATE_CLAUDE_SID="$SID" run_gate "no payload session_id and no CODEX_SESSION_ID: CLAUDE_SESSION_ID is the fallback" state5 -
new_project; mode_file "$SID"; waiting "$SID" ready; completed
GATE_CODEX_SID="sess-B" GATE_CLAUDE_SID="$SID" run_gate "CODEX_SESSION_ID outranks CLAUDE_SESSION_ID" block-claimable -
# The payload's session_id outranks CODEX_SESSION_ID.
new_project; mode_file "$SID"; waiting "$SID" ready; completed
GATE_CODEX_SID="sess-B" run_gate "the payload session_id outranks CODEX_SESSION_ID" state5

# 8. Codex port: the gate finds the records through its own root walk — a
# Stop payload whose cwd is a subdirectory still reads the project's records.
new_project; : > "$PROJ/.stride.md"; mkdir -p "$PROJ/lib/deep"
mode_file "$SID"; waiting "$SID" ready; completed
GATE_NO_PROJECT_ENV=1 GATE_CWD="$PROJ/lib/deep" run_gate "a payload cwd in a subdirectory still finds the waiting record" state5

# 9. The state 5 permit resets the block counter, as every other permit does.
new_project; mode_file "$SID"; waiting "$SID" ready; completed
printf 'W8999 1\n' > "$PROJ/.stride/.stop-gate-blocks"
run_gate "state 5 permit with an earlier block on record" state5
if [ -e "$PROJ/.stride/.stop-gate-blocks" ]; then
  fail "the state 5 permit resets the block counter"
else
  pass "the state 5 permit resets the block counter"
fi

echo "== The skip list (W3326, a port of stride W3324) =="

SKIP_SH="$SCRIPT_DIR/stride-skip-list.sh"
skip_add() {    # <session-id> <ID> — one entry through the helper itself
  CODEX_PROJECT_DIR="$PROJ" CODEX_SESSION_ID="$1" bash "$SKIP_SH" add "$2" failed > /dev/null 2>&1
}

# 10. The next task is on this session's skip list: exclude= goes out, and an
# answer naming the skipped task anyway (an older server) permits, never blocks.
new_project; mode_file "$SID"; completed; skip_add "$SID" W9001
run_gate "the next task on this session's skip list permits, never blocks" skip-permit
assert_eq "the gate sends the skip list as exclude=" \
  "/api/tasks/next?response_view=slim&exclude=W9001" "$(head -n 1 "$REQ_LOG")"
case "$SH_OUT" in
  *W9001*) fail "the skip permit never names the skipped task claimable" ;;
  *) pass "the skip permit never names the skipped task claimable" ;;
esac

# 11. A server that refuses exclude= (422) is asked once more without it, and
# the whole-list check still keeps the skipped task from being named.
new_project; mode_file "$SID"; completed; skip_add "$SID" W4220; skip_add "$SID" W9001
run_gate "a 422 to exclude= retries once without it and still permits" skip-permit
assert_eq "a 422 to exclude=: two requests" "2" "$(wc -l < "$REQ_LOG" | tr -d ' ')"
assert_eq "a 422 to exclude=: the retry carries no exclude=" \
  "/api/tasks/next?response_view=slim" "$(sed -n 2p "$REQ_LOG")"

# 12. A skip list that does not hold the next task changes only the URL.
new_project; mode_file "$SID"; completed; skip_add "$SID" W8000
run_gate "a skip list without the next task still blocks" block-claimable
assert_eq "the exclude= value is the live skip list" \
  "/api/tasks/next?response_view=slim&exclude=W8000" "$(head -n 1 "$REQ_LOG")"

# 13. No skip file: the request is the one this gate always made.
new_project; mode_file "$SID"; completed
run_gate "no skip file: the gate blocks as before" block-claimable
assert_eq "no skip file: no exclude=" "/api/tasks/next?response_view=slim" "$(cat "$REQ_LOG")"

# 14. Another session's continuous-mode file: its skip list is not this
# session's, so the gate neither sends nor honours it.
new_project; mode_file "sess-B"; completed; skip_add "sess-B" W9001
run_gate "another session's skip list is not honoured" block-claimable
assert_eq "another session's skip list: no exclude=" "/api/tasks/next?response_view=slim" "$(cat "$REQ_LOG")"

# 15. Continuous mode off (no mode file): a stray skip file changes nothing.
new_project; completed; skip_add "$SID" W9001
run_gate "no continuous-mode file: a stray skip file changes nothing" block-claimable

# 16. An entry of this session's under the `unknown` sentinel is honoured.
new_project; mode_file unknown; completed; skip_add unknown W9001
run_gate "unknown session: the skip list is honoured" skip-permit

# 17. A held claim never reads the skip list: the claim is still ours.
new_project; mode_file "$SID"; held_claim; skip_add "$SID" W9000
run_gate "a held claim on a skipped task still blocks" block-held

echo
echo "Passed: $PASS  Failed: $FAIL"
[ "$FAIL" -eq 0 ]
