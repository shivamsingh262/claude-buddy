#!/usr/bin/env bash
# Runs hooks/claude-buddy-hook.sh on sample payloads and checks the body it would POST: the short
# fields it derives (todo counts, the error type, a usage limit's reset time, tool_use_id) are there,
# and the text they come from (todos, error messages, tool input) isn't. Each payload goes through
# both paths: with jq, and with jq hidden from PATH (plutil).
#
# Nothing is sent anywhere: `curl` on the hook's PATH is a stand-in that writes the body to a file,
# and HOME is a temp dir, so ~/.claude-buddy (and its port file) is never read.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
HOOK="$ROOT/hooks/claude-buddy-hook.sh"
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/claude-buddy-hook-test.XXXXXX")
trap 'rm -rf "$SCRATCH"' EXIT

failures=0
fail() { echo "  FAIL: $*"; failures=$((failures + 1)); }

# A bin folder holding only what the hook runs, and a curl that saves the request body.
make_bin() { # make_bin <dir> <with jq: yes/no>
  mkdir -p "$1"
  for tool in cat ps; do ln -s "$(command -v "$tool")" "$1/$tool"; done
  [[ $2 == yes ]] && ln -s "$(command -v jq)" "$1/jq"
  cat > "$1/curl" <<'EOF'
#!/bin/bash
/bin/cat > "$BODY_FILE.tmp" && /bin/mv "$BODY_FILE.tmp" "$BODY_FILE"
EOF
  chmod +x "$1/curl"
}

# body <bin dir> <payload>: what the hook would POST for the payload (empty if nothing).
body() {
  local out="$SCRATCH/body.$RANDOM"
  printf '%s' "$2" | env -i HOME="$SCRATCH/home" PATH="$1" BODY_FILE="$out" /bin/bash "$HOOK"
  for _ in $(seq 50); do [[ -e $out ]] && break; sleep 0.1; done
  [[ -e $out ]] && /bin/cat "$out"
  return 0
}

# check <name> <payload> <jq test that must be true> <text that must not appear>...
check() {
  local name=$1 payload=$2 test=$3 b secret mode
  shift 3
  for mode in jq plutil; do
    [[ $mode == jq && $have_jq == no ]] && continue
    b=$(body "$SCRATCH/bin-$mode" "$payload")
    if [[ -z $b ]]; then fail "$name ($mode): nothing sent"; continue; fi
    jq -e "$test" <<<"$b" >/dev/null 2>&1 || fail "$name ($mode): expected $test in $b"
    for secret in "$@"; do
      [[ $b != *"$secret"* ]] || fail "$name ($mode): \"$secret\" left the hook: $b"
    done
  done
}

mkdir -p "$SCRATCH/home"
have_jq=no
command -v jq >/dev/null && have_jq=yes
[[ $have_jq == yes ]] || echo "  (jq not installed: checking the plutil path only)"
[[ $have_jq == yes ]] && make_bin "$SCRATCH/bin-jq" yes
make_bin "$SCRATCH/bin-plutil" no

echo "hook"

check "todo counts" '{"hook_event_name":"PostToolUse","session_id":"s1","cwd":"/tmp","tool_name":"TodoWrite",
  "tool_use_id":"toolu_01AbC",
  "tool_input":{"todos":[{"content":"SECRET-ONE","status":"completed","activeForm":"SECRET-FORM"},
                         {"content":"completed","status":"completed","activeForm":"x"},
                         {"content":"SECRET-THREE","status":"in_progress","activeForm":"x"},
                         {"content":"SECRET-FOUR","status":"pending","activeForm":"x"}]},
  "tool_response":{"oldTodos":[{"content":"SECRET-OLD"}]}}' \
  '.todo_done == 2 and .todo_total == 4 and .tool_use_id == "toolu_01AbC" and .tool_name == "TodoWrite"' \
  SECRET tool_input tool_response activeForm

check "empty todo list" '{"hook_event_name":"PostToolUse","session_id":"s1","tool_name":"TodoWrite","tool_input":{"todos":[]}}' \
  '.todo_done == 0 and .todo_total == 0'

check "other tools send no counts" '{"hook_event_name":"PostToolUse","session_id":"s1","tool_name":"Bash",
  "tool_input":{"command":"SECRET-CMD","todos":[{"status":"completed"}]}}' \
  'has("todo_total") | not' SECRET

check "usage limit" '{"hook_event_name":"StopFailure","session_id":"s1","error":"rate_limit",
  "error_details":"SECRET-DETAILS 429",
  "last_assistant_message":"You'"'"'ve hit your session limit · resets 3:45pm (Europe/London) SECRET-MSG"}' \
  '.error == "rate_limit" and .limit_resets == "3:45pm"' SECRET "session limit" error_details

check "weekly limit" '{"hook_event_name":"StopFailure","session_id":"s1","error":"rate_limit",
  "last_assistant_message":"You'"'"'ve hit your weekly limit · resets Mon 12:00am"}' \
  '.limit_resets == "Mon 12:00am"'

check "error type must look like one" '{"hook_event_name":"StopFailure","session_id":"s1","error":"SECRET text, not a type"}' \
  'has("error") | not' SECRET

check "tool errors stay in the hook" '{"hook_event_name":"PostToolUseFailure","session_id":"s1","tool_name":"Bash",
  "tool_use_id":"toolu_02","error":"Exit code 1: SECRET-OUTPUT","last_assistant_message":"resets 3pm"}' \
  '.tool_use_id == "toolu_02" and (has("error") | not) and (has("limit_resets") | not)' SECRET

check "pre tool use" '{"hook_event_name":"PreToolUse","session_id":"s1","tool_name":"Bash","tool_use_id":"toolu_03",
  "tool_input":{"command":"SECRET-CMD"}}' \
  '.hook_event_name == "PreToolUse" and .tool_use_id == "toolu_03"' SECRET

check "odd tool_use_id is dropped" '{"hook_event_name":"PreToolUse","session_id":"s1","tool_name":"Bash",
  "tool_use_id":"bad\"id with spaces"}' \
  '(.tool_use_id // null) == null'

check "task created: the id, never the subject" '{"hook_event_name":"TaskCreated","session_id":"s1","cwd":"/tmp",
  "task_id":"1","task_subject":"SECRET-SUBJECT","task_description":"SECRET-DESCRIPTION",
  "teammate_name":"SECRET-TEAMMATE","team_name":"SECRET-TEAM"}' \
  '.hook_event_name == "TaskCreated" and .task_id == "1"' SECRET task_subject task_description teammate_name team_name

check "task completed" '{"hook_event_name":"TaskCompleted","session_id":"s1","task_id":"task_7-b",
  "task_subject":"SECRET-SUBJECT"}' \
  '.hook_event_name == "TaskCompleted" and .task_id == "task_7-b"' SECRET

check "a numeric task id is sent as a string" '{"hook_event_name":"TaskCreated","session_id":"s1","task_id":12,
  "task_subject":"SECRET-SUBJECT"}' \
  '.task_id == "12"' SECRET

check "odd task id is dropped" '{"hook_event_name":"TaskCreated","session_id":"s1","task_id":"1; rm -rf /",
  "task_subject":"SECRET-SUBJECT"}' \
  '(.task_id // null) == null' SECRET

check "task_id only goes out with task events" '{"hook_event_name":"PreToolUse","session_id":"s1","tool_name":"Bash",
  "task_id":"1","tool_input":{"command":"SECRET-CMD"}}' \
  'has("task_id") | not' SECRET

check "interrupt: the event, not why" '{"hook_event_name":"Interrupt","session_id":"s1","cwd":"/tmp",
  "reason":"permission_denied","tool_input":{"command":"SECRET-CMD"}}' \
  '.hook_event_name == "Interrupt" and .session_id == "s1" and (has("reason") | not)' SECRET tool_input

if (( failures > 0 )); then
  echo "hook: $failures failure(s)"
  exit 1
fi
echo "hook: all passed"
