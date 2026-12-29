#!/usr/bin/env bash
# test-stride-state.sh — tests for how the hooks handle the board token and a
# project folder that holds files someone else made (D601): links in place of
# the plugin's state files, a linked .stride folder, and a skip reason cut short.
#
# Every case runs against a python3 stand-in server on 127.0.0.1 that logs each
# request, and calls the real curl through a recorder that logs its arguments.
# Every token and address here is made up.
#
# Run: bash hooks/test-stride-state.sh

set -uo pipefail

# Hermetic: nothing inherited may steer the scripts under test.
STATE_HOOKS="${STRIDE_STATE_HOOKS:-}"
while IFS= read -r _v; do unset "$_v"; done < <(compgen -e | grep -E '^(TASK_|STRIDE_|GOAL_|CLAUDE_|CODEX_|HOOK_|AGENT_)|_proxy$|_PROXY$')
SCRIPT_DIR="${STATE_HOOKS:-$(cd "$(dirname "$0")" && pwd)}"
SKILL="$SCRIPT_DIR/../skills/stride-completing-tasks/SKILL.md"

for _need in jq python3 curl; do
  command -v "$_need" > /dev/null 2>&1 || { echo "FATAL: $_need is required" >&2; exit 1; }
done

PASS=0
FAIL=0
pass() { echo "PASS $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL $1"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (expected '$2', got '$3')"; fi; }

ROOT=$(mktemp -d "${TMPDIR:-/tmp}/test-stride-state.XXXXXX")
SERVER_PID=""
cleanup() {
  [ -n "$SERVER_PID" ] && { kill "$SERVER_PID" 2> /dev/null; wait "$SERVER_PID" 2> /dev/null; }
  rm -rf "$ROOT"
}
trap cleanup EXIT

# --- The stand-in server ---
# One JSON line per request in requests.log. The file `activity` holds the
# status of every live report; while `redirect` exists every answer is a 302.
cat > "$ROOT/server.py" << 'PY'
import http.server, json, os, socketserver, sys
root = sys.argv[1]
class H(http.server.BaseHTTPRequestHandler):
    def handle_any(self):
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        with open(os.path.join(root, "requests.log"), "a") as f:
            f.write(json.dumps({"method": self.command, "path": self.path.split("?")[0],
                                "auth": self.headers.get("Authorization"),
                                "extra": self.headers.get("X-User-Setting"),
                                "body": body.decode("utf-8", "replace")}) + "\n")
        status, answer = 200, {"data": {}}
        forced = os.path.join(root, "activity")
        if os.path.exists(os.path.join(root, "redirect")) and self.path != "/stolen":
            status = 302
        elif self.path.endswith("/activity") and os.path.exists(forced):
            status = int(open(forced).read())
            answer = {"error": {"code": "claim_released"}, "code": "claim_released"}
        elif self.path.startswith("/api/tasks/next"):
            answer = {"data": {"identifier": "W9001", "needs_review": False}}
        elif self.path.startswith("/api/tasks/W42"):
            answer = {"data": {"identifier": "W42", "status": "in_progress",
                               "claim_expires_at": "2099-01-01T00:00:00Z", "completed_by_id": None}}
        raw = b"hello" if self.path.endswith("/attachments/5") else json.dumps(answer).encode()
        self.send_response(status)
        if status == 302:
            self.send_header("Location", "http://127.0.0.1:%d/stolen" % self.server.server_address[1])
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)
    do_GET = do_POST = do_PUT = do_PATCH = do_CONNECT = handle_any
    def log_message(self, *a):
        pass
class S(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
s = S(("127.0.0.1", 0), H)
with open(os.path.join(root, "port.tmp"), "w") as f:
    f.write(str(s.server_address[1]))
os.replace(os.path.join(root, "port.tmp"), os.path.join(root, "port"))
s.serve_forever()
PY
python3 "$ROOT/server.py" "$ROOT" > /dev/null 2>&1 &
SERVER_PID=$!
for _i in $(seq 1 40); do [ -s "$ROOT/port" ] && break; sleep 0.25; done
[ -s "$ROOT/port" ] || { echo "FATAL: the stand-in server did not start" >&2; exit 1; }
PORT=$(cat "$ROOT/port")
API="http://127.0.0.1:$PORT"
TOKEN="d601_file_token_4c1e"
LOG="$ROOT/requests.log"

# --- The curl recorder ---
# Logs each argument, and the mode of a body file, then runs the real curl.
mkdir -p "$ROOT/bin" "$ROOT/home" "$ROOT/tmp"
cat > "$ROOT/bin/curl" << REC
#!/usr/bin/env bash
line=CALL
for a in "\$@"; do
  line="\$line [\$a]"
  case "\$a" in @-) ;; @*) line="\$line mode=\$(ls -l "\${a#@}" | cut -c1-10)" ;; esac
done
printf '%s\n' "\$line" >> "$ROOT/curl.log"
exec "$(command -v curl)" "\$@"
REC
chmod +x "$ROOT/bin/curl"
# A user's curl settings, which every request must ignore.
printf 'header = "X-User-Setting: on"\n' > "$ROOT/home/.curlrc"

# --- Projects and runs ---
auth() { printf -- '- **API URL:** `%s`\n- **Local API Token:** `not_this_one`\n- **API Token:** `%s`\n' "$1" "$2" > "$P/.stride_auth.md"; }
new_project() {
  P="$ROOT/project"
  rm -rf "$P" "$ROOT/activity" "$ROOT/redirect" "$ROOT/victims" "$ROOT/elsewhere"
  mkdir -p "$P" "$ROOT/victims"
  printf '## after_doing\n```bash\ntrue\nfalse\n```\n\n## before_review\n```bash\ntrue\n```\n' > "$P/.stride.md"
  auth "$API" "$TOKEN"
  : > "$LOG"
  : > "$ROOT/curl.log"
}
# in_project <command...>: runs it as Codex would, with the recorder first.
in_project() {
  (cd "$P" && HOME="$ROOT/home" TMPDIR="$ROOT/tmp" CODEX_PROJECT_DIR="$P" CODEX_SESSION_ID=s1 PATH="$ROOT/bin:$PATH" \
    STRIDE_WAIT_WINDOW_S=1 STRIDE_WAIT_INTERVAL_S=1 STRIDE_WAIT_LONG_POLL_S=0 "$@")
}
# run <script> <arguments, split on spaces> <stdin> -> RC, OUT, ERR
run() {
  local _in="$3"
  # shellcheck disable=SC2086
  set -- bash "$SCRIPT_DIR/$1.sh" $2
  OUT=$(printf '%s' "$_in" | in_project "$@" 2> "$ROOT/err")
  RC=$?
  ERR=$(cat "$ROOT/err")
}
ATTACHMENT='{"id":5,"filename":"a.txt","byte_size":5,"content_type":"text/plain","sha256":"2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824","download_url":"/api/tasks/42/attachments/5"}'
CLAIM_REPLY='{"data":{"id":42,"identifier":"W42","title":"t","status":"in_progress","needs_review":true,"attachments":['$ATTACHMENT']},"hook":{"name":"before_doing","env":{"AGENT_NAME":"Agent"}},"claim_id":7}'
bash_post() { run stride-hook post "$(jq -nc --arg c "$1" --arg r "$2" '{session_id:"s1",tool_name:"Bash",tool_input:{command:$c},tool_response:{stdout:$r}}')"; }
bash_pre() { run stride-hook pre "$(jq -nc --arg c "$1" '{session_id:"s1",tool_name:"Bash",tool_input:{command:$c}}')"; }
claim() { bash_post "curl -X POST $API/api/tasks/claim" "$CLAIM_REPLY"; }
COMPLETE="curl -X PATCH $API/api/tasks/42/complete -d @payload.json"
before() { bash_pre "$COMPLETE"; }
after() { bash_post "$COMPLETE" '{"data":{"id":42,"identifier":"W42","status":"review","needs_review":true},"hooks":[]}'; }
agent_step() { run stride-hook "$1" '{"session_id":"s1","tool_use_id":"u1","tool_input":{"agent_type":"task-explorer"}}'; }
permission() { run stride-hook user-wait '{"session_id":"s1","hook_event_name":"PermissionRequest"}'; }
outcome() { run stride-hook "hook-outcome $*" ""; }
stop() {
  run stride-stop-gate "" '{"session_id":"s1","hook_event_name":"Stop"}'
  case "$OUT" in *'"decision":"block"'*) SAYS=block ;; *) SAYS=allow ;; esac
}
# The steps, in the file the completing skill writes for the hook.
steps() {
  mkdir -p "$P/.stride"; rm -f "$P/.stride/.outcomes-W42.json"
  jq -nc --arg r "${1-Not needed}" '{workflow_steps:[{name:"explorer",dispatched:true},{name:"planner",dispatched:false,reason:$r}]}' > "$P/.stride/.outcomes-W42.json"
}

# Waits until no more requests arrive.
settle() {
  local _n="" _m _i
  for _i in $(seq 1 30); do
    _m=$(wc -l < "$LOG")
    [ "$_m" = "$_n" ] && return 0
    _n=$_m
    sleep 0.6
  done
}
beat() { rm -f "$P/.stride/.heartbeat-last"; run stride-hook "${1:-heartbeat}" '{}'; settle; }
# Every step reported so far as step:state, sorted.
reports() { settle; jq -r 'select(.path | endswith("/activity")) | .body | fromjson | .events // [] | .[] | select(.step != "heartbeat") | "\(.step):\(.state // "-")"' "$LOG" | sort | paste -sd, -; }
reason() { settle; jq -r 'select(.path | endswith("/activity")) | .body | fromjson | .events // [] | .[] | select(.step == "planner") | if has("reason") then "<\(.reason)>" else "left out" end' "$LOG"; }
requests() { settle; jq -r '"\(.method) \(.path)"' "$LOG" | sort -u | paste -sd, -; }
own() {
  local _f _out=""
  for _f in "$@"; do [ -f "$P/$_f" ] && [ ! -L "$P/$_f" ] || _out="$_out $_f"; done
  printf '%s' "${_out# }"
}

# The rest of a claimed task's life: with the claim, every write and request the
# scripts make in a project.
life() {
  [ -L "$P/.stride" ] || steps
  bash_pre ls
  agent_step agent-step; agent_step agent-step-post
  permission; settle
  run stride-hook user-wait-end '{"session_id":"s1","hook_event_name":"PreModelRequest","kind":"sampling","thread_id":"s1"}'
  run stride-hook user-wait-end '{"session_id":"s1","hook_event_name":"PreModelRequest","kind":"sampling","thread_id":"h1","agent_id":"h1"}'
  run stride-hook user-wait-end '{"session_id":"s1","hook_event_name":"SubagentStop","agent_id":"h1"}'
  run stride-hook user-wait-stop '{"session_id":"s1","hook_event_name":"Stop"}'
  outcome after_doing started; outcome after_doing failed 2
  outcome before_review started; outcome before_review finished
  run stride-continuous "on command" ""
  run stride-skip-list "add W7 failed" ""
  run stride-wait ready ""
  settle
  stop; HELD_SAYS=$SAYS
  echo 404 > "$ROOT/activity"; beat
  echo 409 > "$ROOT/activity"; beat; beat heartbeat-post
  rm -f "$ROOT/activity"; [ -L "$P/.stride" ] || rm -f "$P/.stride/.heartbeat-stopped"
  before; after; settle
  rm -f "$P/.stride/.session-signal-last" 2> /dev/null; beat
  LOOPED=$(own .stride/.loop-state.json .stride/.session-key .stride/.heartbeat-completed .stride/heartbeat.log)
  stop
  run stride-continuous stop ""
}
ROOT_STATE=".stride-changed-files.json .stride-changed-files.json.tmp"
DIR_STATE=".loop-state.json .claim-state.json .heartbeat-claim .task-W42.json .last-api-response.json
  .session-key .heartbeat-last .heartbeat-404 .heartbeat-stopped .heartbeat-completed .heartbeat-notice
  .session-signal-last .session-signal-404 heartbeat.log heartbeat.log.1 .stop-gate-blocks .orchestrator_active
  .continuous-mode .continuous-stop .continuous-waiting .session-skip .agent-step.42.7.explorer.u1
  .step-sent.42.7.claim .hook-attempt.42.7.after_doing.1 .hook-attempt.42.7.after_doing.run
  .user-wait.42.7.main .user-wait.42.7.turn .user-wait-on.42.7 .user-wait-lock.42.7
  .turn-wait.42.7.model .turn-wait.42.7.free .turn-wait.42.7.helper-h1 .turn-wait.42.7.cmd-unknown"

# plant <file|missing|folder>: a link to a victim of that kind for every state
# file that is not there. Each victim shows when it is written, made or put into.
plant() {
  local _f _l
  VICTIMS="$ROOT/victims"
  mkdir -p "$P/.stride"
  for _f in $ROOT_STATE $DIR_STATE; do
    case "$1" in
      file) printf 'SENTINEL\n' > "$VICTIMS/$_f" ;;
      folder) mkdir -p "$VICTIMS/$_f" ;;
    esac
    _l="$P/.stride/$_f"
    case " $ROOT_STATE " in *" $_f "*) _l="$P/$_f" ;; esac
    [ -e "$_l" ] || [ -L "$_l" ] || ln -s "$VICTIMS/$_f" "$_l"
  done
}
harmed() {
  local _f _out=""
  for _f in $ROOT_STATE $DIR_STATE; do
    case "$1" in
      file) [ "$(cat "$VICTIMS/$_f" 2> /dev/null)" = SENTINEL ] || _out="$_out $_f" ;;
      missing) [ -e "$VICTIMS/$_f" ] && _out="$_out $_f" ;;
      folder) [ -d "$VICTIMS/$_f" ] && [ -z "$(ls -A "$VICTIMS/$_f" 2> /dev/null)" ] || _out="$_out $_f" ;;
    esac
  done
  printf '%s' "${_out# }"
}

# --- Links in place of the state files ---
T="a state file that is a link is replaced and the file it points at is unchanged"
new_project; plant file; claim
assert_eq "$T: claim" "0||" "$RC|$(harmed file)|$(own .stride/.claim-state.json .stride/.heartbeat-claim .stride/.task-W42.json .stride/.session-key)"
plant file; life
assert_eq "$T: a whole task" "|" "$(harmed file)|$LOOPED"

T="a state file that is a link to nothing makes no file there"
new_project; plant missing; claim; life
assert_eq "$T" "|" "$(harmed missing)|$LOOPED"

T="a state file that is a link to a folder puts nothing in it"
new_project; plant folder; claim; life
assert_eq "$T" "|" "$(harmed folder)|$LOOPED"

T="a waiting signal and a hook run whose files are links change nothing outside the project"
new_project; claim; settle
for f in .user-wait.42.7.main .user-wait-on.42.7 .user-wait-lock.42.7 .hook-attempt.42.7.after_doing.run .agent-step.42.7.explorer.u1 .heartbeat-last; do
  echo SENTINEL > "$ROOT/victims/$f"; rm -f "$P/.stride/$f"; ln -s "$ROOT/victims/$f" "$P/.stride/$f"
done
permission; outcome after_doing started; agent_step agent-step; run stride-hook heartbeat '{}'; settle
assert_eq "$T" "SENTINEL" "$(cat "$ROOT/victims"/.[a-z]* | sort -u)"

# A link to a device is not a regular file, so the shell would open it.
T="a marker that is a link to a device is not taken as made"
new_project; mkdir "$P/.stride"; ln -s /dev/null "$P/.stride/.step-sent.42.7.claim"; claim
assert_eq "$T" "" "$(reports)"
T="a waiting-signal lock that is a link to a device is not taken as held"
new_project; mkdir "$P/.stride"; ln -s /dev/null "$P/.stride/lock"
(
  eval "$(sed -n '/^stride_user_wait_read() {/,/^}/p; /^stride_user_wait_lock() {/,/^}/p' "$SCRIPT_DIR/stride-hook.sh")"
  stride_user_wait_lock "$P/.stride/lock" me
)
assert_eq "$T" "0|me|" "$?|$(cat "$P/.stride/lock")|$(own .stride/lock)"

# A stop is refused only while its count can be written, so a refusal shows it was.
T="the stop gate refuses no stop when its count is a link, and leaves what it points at alone"
new_project; claim; settle; echo SENTINEL > "$ROOT/victims/count"; ln -s "$ROOT/victims/count" "$P/.stride/.stop-gate-blocks"; stop
assert_eq "$T" "allow|SENTINEL" "$SAYS|$(cat "$ROOT/victims/count")"
T="the stop gate still counts and refuses a stop in a normal project"
new_project; claim; settle; stop
assert_eq "$T" "block|1" "$SAYS|$(sed 's/.* //' "$P/.stride/.stop-gate-blocks" 2> /dev/null)"

# The temporary names used to end in the process id, which can be linked beforehand.
T="continuous mode writes through no temporary file made beforehand"
new_project; mkdir "$P/.stride"; echo SENTINEL > "$ROOT/victims/mode"
OUT=$(in_project bash -c 'ln -s "$0" "$CODEX_PROJECT_DIR/.stride/.continuous-mode.tmp.$$"; exec "$@"' "$ROOT/victims/mode" bash "$SCRIPT_DIR/stride-continuous.sh" on command)
assert_eq "$T" "on|SENTINEL|" "$OUT|$(cat "$ROOT/victims/mode")|$(own .stride/.continuous-mode)"
T="continuous mode and the skip list replace a link in their file's place"
for v in file folder; do
  new_project; mkdir "$P/.stride"; echo SENTINEL > "$ROOT/victims/file"; mkdir "$ROOT/victims/folder"
  ln -s "$ROOT/victims/$v" "$P/.stride/.continuous-mode"; ln -s "$ROOT/victims/$v" "$P/.stride/.session-skip"
  run stride-continuous "on command" ""; said="$OUT"; run stride-skip-list "add W7 failed" ""
  assert_eq "$T: $v" "on|added|SENTINEL||" \
    "$said|$OUT|$(cat "$ROOT/victims/file")|$(ls "$ROOT/victims/folder")|$(own .stride/.continuous-mode .stride/.session-skip)"
done
T="the skip list is not added to a named pipe"
new_project; mkdir "$P/.stride"; mkfifo "$P/.stride/.session-skip"
in_project perl -e 'alarm 10; exec @ARGV' bash "$SCRIPT_DIR/stride-skip-list.sh" add W7 failed > "$ROOT/out" 2> /dev/null
# Opening the pipe frees a write that waits in it.
perl -MFcntl -e 'sysopen(F, $ARGV[0], O_RDONLY | O_NONBLOCK); sleep 1' "$P/.stride/.session-skip"
assert_eq "$T" "not added" "$(cat "$ROOT/out")"
T="a stop count is not kept from being written by a file made beforehand"
new_project; claim; settle
OUT=$(printf '{"session_id":"s1"}' | in_project bash -c 'ln -s "$0" "$CODEX_PROJECT_DIR/.stride/.stop-gate-blocks.$$"; exec "$@"' "$ROOT/victims/count2" bash "$SCRIPT_DIR/stride-stop-gate.sh" 2> /dev/null)
assert_eq "$T" "block|no" "$(printf '%s' "$OUT" | jq -r .decision)|$([ -e "$ROOT/victims/count2" ] && echo yes || echo no)"

# A file past 64 KiB is moved to heartbeat.log.1 first.
T="a log that is full turns over without following a link"
new_project; claim; settle
mkdir -p "$ROOT/victims/log1"; ln -s "$ROOT/victims/log1" "$P/.stride/heartbeat.log.1"
head -c 70000 /dev/zero | tr '\0' x > "$P/.stride/heartbeat.log"
echo 404 > "$ROOT/activity"; beat
assert_eq "$T" "|70000|1" "$(ls -A "$ROOT/victims/log1")|$(wc -c < "$P/.stride/heartbeat.log.1" 2> /dev/null | tr -d ' ')|$(grep -c http=404 "$P/.stride/heartbeat.log")"
T="the log grows by a line while it is a regular file"
rm -f "$P/.stride/.heartbeat-404"; beat
assert_eq "$T" 2 "$(grep -c http=404 "$P/.stride/heartbeat.log")"

# The skills write these with a plain > or tee.
T="a file the agent writes itself is no link once its command runs"
new_project; mkdir -p "$P/.stride/.runner-W42" "$ROOT/victims/.runner-W42"
AGENT_FILES=".stride/.orchestrator_active .stride/.last-api-response.json .stride/.review-W42-r1.json
  .stride/.runner-W42/notes.md .stride-changed-files.json .stride-changed-files.json.tmp"
for f in $AGENT_FILES; do echo SENTINEL > "$ROOT/victims/${f#.stride/}"; ln -s "$ROOT/victims/${f#.stride/}" "$P/$f"; done
echo mine > "$P/.stride/.review-W41-r1.json"
bash_pre ls
for f in $AGENT_FILES; do echo new > "$P/$f"; done
assert_eq "$T" "0|SENTINEL|mine" "$RC|$(for f in $AGENT_FILES; do cat "$ROOT/victims/${f#.stride/}"; done | sort -u)|$(cat "$P/.stride/.review-W41-r1.json")"

# --- A linked .stride folder ---
T="a .stride folder that is a link stops the hook's writes"
new_project; claim; settle; steps
mv "$P/.stride" "$ROOT/elsewhere"; ln -s "$ROOT/elsewhere" "$P/.stride"
rm -f "$ROOT/elsewhere/.heartbeat-last"
touch "$ROOT/elsewhere/.user-wait.42.7.main"
echo '4242:1 no longer yours' > "$ROOT/elsewhere/.heartbeat-notice"
ln -s "$ROOT/victims/x" "$ROOT/elsewhere/a-link"
same() { (cd "$ROOT/elsewhere" && find . | sort && find . -type f -exec cksum {} + | sort); }
same > "$ROOT/names"; : > "$LOG"
claim; assert_eq "$T: the claim" "0|yes" "$RC|$(printf '%s' "$ERR" | grep -q 'is a symlink; not recording' && echo yes)"
life
for ph in user-wait-end heartbeat-post; do run stride-hook "$ph" '{"session_id":"s1","hook_event_name":"SessionEnd"}'; done
assert_eq "$T: the folder it points at has the same files with the same text" "" "$(same | diff "$ROOT/names" -)"
assert_eq "$T: no report is sent" "" "$(jq -r .path "$LOG" | grep -E 'activity|signal')"
assert_eq "$T: a stop is allowed" "allow|allow" "$HELD_SAYS|$SAYS"
run stride-continuous "on command" ""; assert_eq "$T: continuous mode stays off" off "$OUT"
run stride-skip-list "add W7 failed" ""; assert_eq "$T: the skip list takes nothing" "not added" "$OUT"
touch "$ROOT/elsewhere/.continuous-stop"; run stride-wait ready ""
assert_eq "$T: the wait takes no stop file from it" "no|yes" \
  "$(printf %s "$OUT" | grep -qi stop && echo yes || echo no)|$([ -e "$ROOT/elsewhere/.continuous-stop" ] && echo yes || echo no)"

# --- A skip reason ---
# 198 x's, a space, then a word: the 200th character is the word's first.
X=$(printf 'x%.0s' $(seq 1 198))
cut_case() { new_project; claim; settle; : > "$LOG"; steps "$2"; before; assert_eq "$1" "$3" "$(reason)"; }
cut_case "a skip reason longer than 200 characters ends at a whole word" "$X secret_half_of_a_token" "<$X>"
cut_case "a skip reason one word longer than the limit loses that word" "$X y z" "<$X y>"
cut_case "a skip reason of exactly 200 characters is whole" "$X y" "<$X y>"
cut_case "a skip reason of 201 characters loses the word it would cut" "$X yz" "<$X>"
cut_case "a skip reason of one long word is left out" "$X$X" "left out"
cut_case "a short skip reason is unchanged" "Not needed, it is small " "<Not needed, it is small >"

# --- Projects with and without the plugin's files ---
T="a project with no .stride_auth.md and no .stride folder sends nothing and prints nothing"
new_project; rm "$P/.stride_auth.md" "$P/.stride.md"; said=""
for ph in heartbeat heartbeat-post agent-step agent-step-post user-wait user-wait-end user-wait-stop "hook-outcome after_doing started"; do
  run stride-hook "$ph" '{"session_id":"s1","hook_event_name":"PermissionRequest","tool_input":{"agent_type":"task-explorer"}}'; said="$said$RC$OUT$ERR"
done
assert_eq "$T" "00000000||no" "$said|$(requests)|$([ -e "$P/.stride" ] && echo yes || echo no)"
bash_pre ls; said="$RC$OUT$ERR"; bash_post ls ""; said="$said$RC$OUT$ERR"
run stride-stop-gate "" '{"session_id":"s1"}'
assert_eq "$T: a shell command and a stop" "000|" "$said$RC$OUT|$(requests)"

T="a full claim and completion against a local fake server sends every report as before"
new_project; claim; steps; settle
agent_step agent-step; agent_step agent-step-post
outcome after_doing started; outcome after_doing finished
outcome before_review started; outcome before_review finished
before; after
assert_eq "$T" "after_doing:finished,after_doing:started,before_review:finished,before_review:started,claim:finished,complete:started,explorer:finished,explorer:started,planner:skipped" "$(reports)"
assert_eq "$T: all with the file's token" "Bearer $TOKEN" "$(jq -r .auth "$LOG" | sort -u)"
assert_eq "$T: and the attachment is there" "hello" "$(cat "$P/.stride/attachments/W42/"*a.txt 2> /dev/null)"
assert_eq "$T: and leaves no unfinished file" "" "$(find "$P/.stride" -name 'state.*' -o -name 'task-file.*' -o -name '*.tmp*' | head -3)"

# --- The token and the address ---
put_block() {
  awk '/Copy-pasteable `## after_doing` block/{f=1} f && /^_cf="\$ROOT/{p=1} f && p && /^```$/{exit} p' "$SKILL"
}
upload() {
  printf '[{"path":"a b.txt","diff":"+D601DIFFSENTINEL 100%% \\n \\"q\\""}]' > "$P/.stride-changed-files.json"
  in_project env ROOT="$P" STRIDE_API_URL="$API" STRIDE_API_TOKEN="$TOKEN" TASK_ID=42 bash -c "$1$(put_block)" > /dev/null 2>&1
}
# complete_block: the command the completing skill has the agent run, for W42.
complete_block() {
  printf '{"completion_notes":"n","completion_summary":"s"}' > "$P/.stride/.outcomes-W42.json"
  printf '[{"path":"a b.txt","diff":"+D601DIFFSENTINEL"}]' > "$P/.stride-changed-files.json"
  awk '/^## API Request Format/{f=1} f && /^```/{if (p) exit; if (/bash/) {p=1; next}} p' "$SKILL" \
    | sed "s/<identifier>/W42/; s/<numeric id>/42/" > "$ROOT/block.sh"
  in_project env STRIDE_API_URL="$API" STRIDE_API_TOKEN="$TOKEN" TASK_ID=42 bash "$ROOT/block.sh" > /dev/null 2>&1
}
T="the token and the diff do not appear in the arguments of any curl call"
new_project; claim; settle; life; upload ""
left=$([ -e "$P/.stride-changed-files.json" ] && echo yes || echo no)
steps; complete_block
assert_eq "$T: the completion command sends them" "Bearer $TOKEN|n|+D601DIFFSENTINEL" \
  "$(jq -r 'select(.path | test("/complete")) | .auth + "|" + (.body | fromjson | .completion_notes + "|" + .changed_files[0].diff)' "$LOG")"
assert_eq "$T: nor in any command of the skills" "" \
  "$(grep -rnE -- '-H "Authorization|(^ *|&& |\$\()curl +-[^q]|-d "\$\(' "$SCRIPT_DIR/../skills" --include=SKILL.md | cut -c1-160)"
printf '{"identifier":"W8999","needs_review":false,"completed_at":"%s","session_id":"s1"}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$P/.stride/.loop-state.json"
rm -f "$P/.stride/.stop-gate-blocks" "$P/.stride/.claim-state.json" "$P/.stride/.continuous-mode"; stop
calls=$(grep '^CALL' "$ROOT/curl.log" | grep -v -- '--version')
for path in tasks/42/activity agent_sessions/signal attachments/5 changed_files tasks/W42 tasks/next 42/complete; do
  assert_eq "$T: the $path call was made" yes "$(printf '%s\n' "$calls" | grep -q "$path" && echo yes || echo no)"
done
assert_eq "$T: the token" 0 "$(printf '%s\n' "$calls" | grep -c "$TOKEN")"
assert_eq "$T: the diff" 0 "$(printf '%s\n' "$calls" | grep -c 'SENTINEL\|"data":\|"diff"')"
T="every curl call ignores the user's curl settings and has a time limit"
assert_eq "$T: settings" "" "$(grep '^CALL' "$ROOT/curl.log" | grep -v '^CALL \[-q\]')"
assert_eq "$T: time limit" "" "$(printf '%s\n' "$calls" | grep -v '\[--max-time\] \[[0-9]')"
assert_eq "$T: the server sees none of them" null "$(jq -r .extra "$LOG" | sort -u)"
assert_eq "$T: in every script" "" \
  "$(grep -nE '(^|[ (|])curl +-' "$SCRIPT_DIR"/stride-*.sh "$SCRIPT_DIR/check-plugin-current.sh" | grep -vE ':[0-9]+: *#|curl -q |Refused|printf|echo' | cut -c1-160)"
assert_eq "$T: in every command of the skills" "" "$(perl -0777 -ne 's/\\\n/ /g; for (split /\n/) {
  print "$ARGV: $_\n" if /(^\s*|&& |\$\()curl +-/ && /STRIDE_API_URL/ && !/--max-time \d/ }' "$SCRIPT_DIR"/../skills/*/SKILL.md | cut -c1-200)"
T="every curl call with the token keeps a request for this computer out of a proxy"
assert_eq "$T" "" "$(cat "$SCRIPT_DIR"/stride-hook.sh "$SCRIPT_DIR"/stride-stop-gate.sh "$SCRIPT_DIR"/stride-wait.sh \
  | grep -F 'Authorization: Bearer %s' | grep -vE 'curl -q -sS? --globoff \$\(stride_no_proxy "\$')"

T="the diff the skill uploads goes through a private temporary file that is deleted"
assert_eq "$T" "-rw-------|" "$(grep changed_files "$ROOT/curl.log" | sed 's/.*mode=//; s/ .*//')|$(ls "$ROOT/tmp" | grep stride-upload)"
assert_eq "$T: the server gets the diff" '+D601DIFFSENTINEL 100% \n "q"' \
  "$(jq -r 'select(.path | endswith("/changed_files")) | .body | fromjson | .changed_files.data | @base64d | fromjson | .[0].diff | tojson | fromjson' "$LOG" | paste -sd'~' - | sed 's/ ~/ \\n/')"
assert_eq "$T: and the copy is gone after it" no "$left"
T="without base64 the skill uploads the diff as plain JSON"
new_project; upload 'command() { [ "$2" != base64 ]; }; '
assert_eq "$T" "a b.txt" "$(jq -r '.body | fromjson | .changed_files[0].path' "$LOG")"

# One stop check, one wait and one heartbeat with this address and token.
asks() {
  new_project; claim; settle; : > "$LOG"; auth "$1" "$2"
  stop; beat; run stride-wait ready ""
}
ALL="GET /api/tasks/W42,GET /api/tasks/next,POST /api/tasks/42/activity"
T="localhost and a trailing slash are accepted"
asks "http://localhost:$PORT/" "$TOKEN"; assert_eq "$T" "$ALL" "$(requests)"
# Each reaches the stand-in server, or another, if it is accepted or cut short.
T="an http address that is not this computer, or holds other characters, sends nothing"
for bad in "http://127.1:$PORT" "http://LOCALHOST:$PORT" "http://127.0.0.1:$PORT@example.invalid" "http://localhost:$PORT/ä" \
  "http://127.0.0.1:$PORT\"x" "http://127.0.0.1:$PORT x"; do
  asks "$bad" "$TOKEN"; assert_eq "$T: $bad" "|config missing|allow" "$(requests)|$OUT|$SAYS"
done
T="a token with characters no token has sends nothing"
asks "$API" 'bad!token'; assert_eq "$T" "|config missing" "$(requests)|$OUT"
T="a file with only an address or only a token sends nothing"
new_project; claim; settle; : > "$LOG"
printf -- '- **API URL:** `%s`\n' "$API" > "$P/.stride_auth.md"; stop; beat; run stride-wait ready ""
printf -- '- **API Token:** `%s`\n' "$TOKEN" > "$P/.stride_auth.md"; stop; beat; run stride-wait ready ""
assert_eq "$T" "" "$(requests)"
T="a redirect is not followed with the token"
new_project; claim; settle; : > "$LOG"; : > "$ROOT/redirect"; stop; beat; run stride-wait ready ""
assert_eq "$T" "$ALL" "$(requests)"
T="a proxy setting does not send a request for this computer elsewhere"
export http_proxy="http://127.0.0.1:1" ALL_PROXY="http://127.0.0.1:1"
asks "$API" "$TOKEN"; assert_eq "$T" "$ALL" "$(requests)"
unset http_proxy ALL_PROXY
T="the diff the skill uploads goes only over https or to this computer"
real="$API"
for bad in "http://127.1:$PORT" "http://LOCALHOST:$PORT" "http://127.0.0.1:$PORT@127.1:$PORT"; do
  new_project; API="$bad"; upload ""; API="$real"
  assert_eq "$T: $bad" "|yes" "$(requests)|$([ -e "$P/.stride-changed-files.json" ] && echo yes || echo no)"
done
T="the diff the skill uploads to this computer goes through no proxy"
new_project; export http_proxy="http://127.0.0.1:1" ALL_PROXY="http://127.0.0.1:1"
upload ""; unset http_proxy ALL_PROXY
assert_eq "$T" "PUT /api/tasks/42/changed_files" "$(requests)"
T="the user's own no_proxy list still holds for an https server"
export https_proxy="http://127.0.0.1:$PORT"
asks "https://stride.invalid" "$TOKEN"; assert_eq "$T: the proxy is used without it" "CONNECT stride.invalid:443" "$(requests)"
export no_proxy="stride.invalid"
asks "https://stride.invalid" "$TOKEN"; assert_eq "$T" "" "$(requests)"
unset https_proxy no_proxy

echo
echo "Passed: $PASS  Failed: $FAIL"
[ "$FAIL" -eq 0 ]
