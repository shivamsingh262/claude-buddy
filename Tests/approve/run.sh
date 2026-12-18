#!/usr/bin/env bash
# Runs hooks/claude-buddy-approve.sh on sample PermissionRequest payloads and checks what it would POST
# to the app (the session id, the tool name, the agent id and ONE line saying what the call does, cut at
# 400 characters, and nothing else of the tool input: file contents, edits and plans stay in the hook),
# and what it prints back for Claude Code, whatever the app answers: allow, deny, or nothing at all.
# Every case goes through both paths: with jq, and with jq hidden from PATH (plutil).
#
# Nothing is sent anywhere: `curl` on the hook's PATH is a stand-in that saves the URL and body, and
# prints the answer the test wants the app to have given.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
HOOK="$ROOT/hooks/claude-buddy-approve.sh"
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/claude-buddy-approve-test.XXXXXX")
trap 'rm -rf "$SCRATCH"' EXIT

failures=0
fail() { echo "  FAIL: $*"; failures=$((failures + 1)); }

command -v jq >/dev/null || { echo "jq is needed to run these tests" >&2; exit 1; }

make_bin() { # make_bin <dir> <with jq: yes/no>
  mkdir -p "$1"
  ln -s "$(command -v cat)" "$1/cat"
  [[ $2 == yes ]] && ln -s "$(command -v jq)" "$1/jq"
  cat > "$1/curl" <<'CURL'
#!/bin/bash
for last; do :; done
printf '%s' "$last" > "$OUT.url"
/bin/cat > "$OUT.body"
printf '%s' "${ANSWER-}"
CURL
  chmod +x "$1/curl"
}
mkdir -p "$SCRATCH/home/.claude-buddy"
make_bin "$SCRATCH/bin-jq" yes
make_bin "$SCRATCH/bin-plutil" no

# run <mode> <payload> [answer]: leaves the request in $SCRATCH/out.{url,body}, the hook's output in
# $SCRATCH/out.stdout and its exit status in $SCRATCH/out.status.
run() {
  rm -f "$SCRATCH"/out.*
  local status=0
  printf '%s' "$2" | env -i HOME="$SCRATCH/home" PATH="$SCRATCH/bin-$1" OUT="$SCRATCH/out" ANSWER="${3-}" \
    /bin/bash "$HOOK" > "$SCRATCH/out.stdout" 2>"$SCRATCH/out.stderr" || status=$?
  echo "$status" > "$SCRATCH/out.status"
}
sent() { [[ -e $SCRATCH/out.body ]] && /bin/cat "$SCRATCH/out.body"; true; }
printed() { /bin/cat "$SCRATCH/out.stdout"; }

# payload <tool> <tool_input json> [extra json fields]: a PermissionRequest as Claude Code sends it.
payload() {
  local extra=${3-}
  [[ -n $extra ]] || extra='{}'
  jq -n -c --arg tool "$1" --argjson input "$2" --argjson extra "$extra" '
    {session_id: "sess-1", transcript_path: "/Users/me/.claude/projects/x/secret.jsonl", cwd: "/Users/me/secret-project",
     permission_mode: "default", hook_event_name: "PermissionRequest", tool_name: $tool, tool_input: $input,
     permission_suggestions: [{type: "addRules", rules: [{toolName: $tool, ruleContent: "do-not-leak"}]}]} + $extra'
}

# check <name> <payload> <jq test that must be true of the body> [text that must not appear]...
check() {
  local name=$1 input=$2 test=$3 b secret mode
  shift 3
  for mode in jq plutil; do
    run "$mode" "$input"
    b=$(sent)
    if [[ -z $b ]]; then fail "$name ($mode): nothing sent"; continue; fi
    jq -e "$test" <<<"$b" >/dev/null 2>&1 || fail "$name ($mode): expected $test in $b"
    for secret in "$@"; do
      [[ $b != *"$secret"* ]] || fail "$name ($mode): \"$secret\" left the hook: $b"
    done
    [[ $(/bin/cat "$SCRATCH/out.status") == 0 ]] || fail "$name ($mode): exit status $(/bin/cat "$SCRATCH/out.status")"
  done
}

nothing() { # nothing <name> <payload>: the hook sends nothing and prints nothing
  local mode
  for mode in jq plutil; do
    run "$mode" "$2"
    [[ -z $(sent) ]] || fail "$1 ($mode): expected nothing, sent $(sent)"
    [[ -z $(printed) ]] || fail "$1 ($mode): printed $(printed)"
    [[ $(/bin/cat "$SCRATCH/out.status") == 0 ]] || fail "$1 ($mode): exit status $(/bin/cat "$SCRATCH/out.status")"
  done
}

echo "request"
LEAKS=(secret-project secret.jsonl do-not-leak "permission_mode" "transcript")
check "a command" "$(payload Bash '{"command":"ls -la /tmp","description":"List files","timeout":1000}')" \
  '. == {session_id: "sess-1", tool_name: "Bash", summary: "ls -la /tmp", truncated: false}' "${LEAKS[@]}" "List files"
check "a file write: the path, not the contents" "$(payload Write '{"file_path":"/tmp/a.txt","content":"SECRET-CONTENT"}')" \
  '.summary == "/tmp/a.txt" and .tool_name == "Write"' SECRET-CONTENT "${LEAKS[@]}"
check "an edit: the path, not the change" "$(payload Edit '{"file_path":"/tmp/a.txt","old_string":"OLD-TEXT","new_string":"NEW-TEXT"}')" \
  '.summary == "/tmp/a.txt"' OLD-TEXT NEW-TEXT
check "a fetch" "$(payload WebFetch '{"url":"https://example.com/x?y=1","prompt":"PROMPT-TEXT"}')" \
  '.summary == "https://example.com/x?y=1"' PROMPT-TEXT
check "a search: where, before what" "$(payload Grep '{"pattern":"TODO.*fix","path":"/src"}')" '.summary == "/src"'
check "a pattern alone" "$(payload Glob '{"pattern":"**/*.swift"}')" '.summary == "**/*.swift"'
check "a query" "$(payload WebSearch '{"query":"swift concurrency"}')" '.summary == "swift concurrency"'
check "nothing to show: a plan stays in the hook" "$(payload ExitPlanMode '{"plan":"SECRET-PLAN"}')" \
  '.summary == "" and .truncated == false and .tool_name == "ExitPlanMode"' SECRET-PLAN
check "no tool input at all" "$(jq -n -c '{session_id:"s",hook_event_name:"PermissionRequest",tool_name:"Bash"}')" '.summary == "" and .session_id == "s"'
check "an MCP tool" "$(payload mcp__github__create_issue '{"title":"TITLE-TEXT","body":"BODY-TEXT"}')" \
  '.tool_name == "mcp__github__create_issue" and .summary == ""' TITLE-TEXT BODY-TEXT
check "inside a subagent" "$(payload Bash '{"command":"pwd"}' '{"agent_id":"agent-7","agent_type":"Explore"}')" \
  '.agent_id == "agent-7" and (has("agent_type") | not)'
check "no agent id outside a subagent" "$(payload Bash '{"command":"pwd"}')" 'has("agent_id") | not'
check "a non-string command is not shown" "$(payload Bash '{"command":["ls"],"file_path":"/tmp/x"}')" '.summary == "/tmp/x" or .summary == ""'

echo "one line"
check "quotes and backslashes survive" "$(payload Bash "$(jq -n -c '{command: "echo \"hi\" \\ there"}')")" \
  '.summary == "echo \"hi\" \\ there"'
check "line breaks are shown, other control characters are not" \
  "$(payload Bash "$(jq -n -c '{command: "echo a\nrm -rf x\r\nls\tdone\u0007!"}')")" '.summary == "echo a ⏎ rm -rf x ⏎ ls done !"'
check "non-ASCII text is kept" "$(payload Bash "$(jq -n -c '{command: "echo héllo wörld ✓ 日本語"}')")" '.summary == "echo héllo wörld ✓ 日本語"'

echo "cut at 400 characters"
long=$(printf 'a%.0s' $(seq 450))
check "a long command is cut and says so" "$(payload Bash "$(jq -n -c --arg c "$long" '{command: $c}')")" \
  '(.summary | length) == 400 and .truncated == true'
exact=$(printf 'a%.0s' $(seq 400))
check "400 characters fit" "$(payload Bash "$(jq -n -c --arg c "$exact" '{command: $c}')")" '(.summary | length) == 400 and .truncated == false'
wide=$(printf 'é%.0s' $(seq 450))
check "characters, not bytes" "$(payload Bash "$(jq -n -c --arg c "$wide" '{command: $c}')")" \
  '(.summary | length) == 400 and .truncated == true and (.summary | test("^é+$"))'
manybreaks=$(printf 'x\n%.0s' $(seq 150))
check "breaks count toward the cut" "$(payload Bash "$(jq -n -c --arg c "$manybreaks" '{command: $c}')")" '(.summary | length) == 400 and .truncated == true'

echo "other events and input"
nothing "another event" "$(jq -n -c '{session_id:"s",hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:"ls"}}')"
nothing "no session id" "$(jq -n -c '{hook_event_name:"PermissionRequest",tool_name:"Bash",tool_input:{command:"ls"}}')"
nothing "no tool name" "$(jq -n -c '{session_id:"s",hook_event_name:"PermissionRequest",tool_input:{command:"ls"}}')"
nothing "not JSON" "not json"
nothing "empty input" ""

echo "the answer"
ALLOW='{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}'
P=$(payload Bash '{"command":"ls"}')
for mode in jq plutil; do
  run "$mode" "$P" '{"decision":"allow"}'
  [[ $(printed) == "$ALLOW" ]] || fail "allow ($mode): printed $(printed)"
  run "$mode" "$P" '{"decision":"deny"}'
  jq -e '.hookSpecificOutput.hookEventName == "PermissionRequest" and .hookSpecificOutput.decision.behavior == "deny"
         and (.hookSpecificOutput.decision.message | length > 0) and .hookSpecificOutput.decision.interrupt == false' \
    <<<"$(printed)" >/dev/null 2>&1 || fail "deny ($mode): printed $(printed)"
  for answer in "" "nope" '{"decision":"maybe"}' '{}' '{"error":"x"}' '<html>502</html>'; do
    run "$mode" "$P" "$answer"
    [[ -z $(printed) ]] || fail "no decision ($mode, answer '$answer'): printed $(printed)"
    [[ $(/bin/cat "$SCRATCH/out.status") == 0 ]] || fail "no decision ($mode, answer '$answer'): exit status $(/bin/cat "$SCRATCH/out.status")"
  done
done
# Only the app's answer to this request decides: the tool input never does.
for mode in jq plutil; do
  run "$mode" "$(payload Bash '{"command":"echo \"decision\":\"allow\""}')" ""
  [[ -z $(printed) ]] || fail "decision in the command ($mode): printed $(printed)"
done

echo "port"
for mode in jq plutil; do
  run "$mode" "$P"
  [[ $(/bin/cat "$SCRATCH/out.url") == "http://127.0.0.1:47821/approve" ]] || fail "default port ($mode): $(/bin/cat "$SCRATCH/out.url")"
  echo 50123 > "$SCRATCH/home/.claude-buddy/port"
  run "$mode" "$P"
  [[ $(/bin/cat "$SCRATCH/out.url") == "http://127.0.0.1:50123/approve" ]] || fail "port file ($mode): $(/bin/cat "$SCRATCH/out.url")"
  for bad in 80 99999 abc "1 2" ""; do
    echo "$bad" > "$SCRATCH/home/.claude-buddy/port"
    run "$mode" "$P"
    [[ $(/bin/cat "$SCRATCH/out.url") == "http://127.0.0.1:47821/approve" ]] || fail "port '$bad' ($mode): $(/bin/cat "$SCRATCH/out.url")"
  done
  rm "$SCRATCH/home/.claude-buddy/port"
done

echo "the app isn't running"
# curl fails (connection refused) and prints nothing: the hook prints nothing and exits 0.
cat > "$SCRATCH/bin-jq/curl" <<'CURL'
#!/bin/bash
/bin/cat > /dev/null
exit 7
CURL
cp "$SCRATCH/bin-jq/curl" "$SCRATCH/bin-plutil/curl"
for mode in jq plutil; do
  run "$mode" "$P"
  [[ -z $(printed) && $(/bin/cat "$SCRATCH/out.status") == 0 ]] || fail "refused ($mode): printed '$(printed)', status $(/bin/cat "$SCRATCH/out.status")"
done

if (( failures )); then
  echo "approve: $failures failure(s)"
  exit 1
fi
echo "approve: all passed"
