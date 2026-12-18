#!/bin/bash
# Claude Buddy approval hook for Claude Code. Opt-in: scripts/install-hooks.sh --with-approvals.
#
# Registered for PermissionRequest, next to the normal hook (which still reports the event). It asks
# Claude Buddy on 127.0.0.1 (POST /approve) whether you allowed or denied this tool call with the buddy's
# Allow and Deny buttons, waits for the answer, and prints Claude Code's decision for it.
#
# Claude Code's own prompt in the terminal stays open meanwhile and works as always: answer there and
# the buddy drops its card. Whenever there's no answer from the buddy (the app isn't running, approving
# from the buddy is off in its settings, you chose "Ask in terminal", the call is too long to review,
# the wait ran out), this prints nothing and exits 0, which Claude Code takes as "no decision", so the
# terminal prompt decides, exactly as without this hook.
#
# What it sends, to the app on 127.0.0.1 and nowhere else: the session id, the tool name, the agent id
# (inside a subagent), and ONE LINE saying what the call does: the command, file path, URL or search it
# was asked for, with line breaks shown as " ⏎ ", control characters dropped and cut at 400 characters
# ("truncated": true says it was cut, and then the app won't offer Allow: you can't approve what you
# can't read). That line is kept in memory while the card is up; it is not saved, and not in GET /state.
# The rest of the tool input and everything else in the payload never leaves the hook.
#
# Port: 47821, or the number in ~/.claude-buddy/port.

port=47821
if [ -r "$HOME/.claude-buddy/port" ]; then
  read -r p < "$HOME/.claude-buddy/port"
  case $p in ''|*[!0-9]*) ;; *) [ "$p" -ge 1024 ] 2>/dev/null && [ "$p" -le 65535 ] && port=$p ;; esac
fi

payload=$(cat)

# Only without jq (plutil, macOS 12+, reads the JSON). Characters, not bytes, so a cut never splits one.
export LC_ALL=en_US.UTF-8

# One line of plain text: line breaks shown as " ⏎ " (so a second command on the next line is visible),
# other control characters turned into spaces.
oneline() {
  local v=$1
  v=${v//$'\r\n'/ ⏎ }
  v=${v//$'\n'/ ⏎ }
  v=${v//$'\r'/ ⏎ }
  printf '%s' "${v//[[:cntrl:]]/ }"
}

json_escape() {
  local v=$1
  v=${v//\\/\\\\}
  printf '%s' "${v//\"/\\\"}"
}

# Prints a string field's value; fails if it's missing, null, not a string or empty.
raw_string() { # raw_string <plutil key path>
  local v
  v=$(printf '%s' "$payload" | /usr/bin/plutil -extract "$1" raw -expect string -n -o - - 2>/dev/null && printf x) || return 1
  v=${v%x}
  [ -n "$v" ] || return 1
  printf '%s' "$v"
}

# The request body, or nothing if the payload can't be read: at most 400 characters of the summary, and
# "truncated": true when there was more.
request() {
  if command -v jq >/dev/null 2>&1; then
    printf '%s' "$payload" | jq -c '
      def clean: gsub("\r\n|\r|\n"; " ⏎ ") | gsub("[[:cntrl:]]"; " ");
      def text: type == "string" and length > 0;
      select(.hook_event_name == "PermissionRequest" and (.session_id | text) and (.tool_name | text))
      | ((.tool_input | objects | (.command // .file_path // .path // .url // .pattern // .query) | strings) // "" | clean) as $s
      | {session_id, tool_name} + (if .agent_id | text then {agent_id} else {} end)
        + {summary: $s[0:400], truncated: ($s | length > 400)}' 2>/dev/null
    return
  fi
  local json k v cut=false
  [ "$(raw_string hook_event_name)" = PermissionRequest ] || return 1
  v=$(raw_string session_id) || return 1
  json="\"session_id\":\"$(json_escape "$(oneline "$v")")\""
  v=$(raw_string tool_name) || return 1
  json="$json,\"tool_name\":\"$(json_escape "$(oneline "$v")")\""
  v=$(raw_string agent_id) && json="$json,\"agent_id\":\"$(json_escape "$(oneline "$v")")\""
  local summary=""
  for k in command file_path path url pattern query; do
    v=$(raw_string "tool_input.$k") || continue
    summary=$(oneline "$v")
    if [ ${#summary} -gt 400 ]; then cut=true; summary=${summary:0:400}; fi
    break
  done
  printf '{%s,"summary":"%s","truncated":%s}' "$json" "$(json_escape "$summary")" "$cut"
}

body=$(request) && [ -n "$body" ] || exit 0

# Holds the connection until you answer, so a long wait (a little under the timeout install-hooks.sh sets).
answer=$(printf '%s' "$body" | curl -sf --connect-timeout 0.5 --max-time 140 \
  -H 'Content-Type: application/json' -H 'Expect:' --data-binary @- "http://127.0.0.1:$port/approve" 2>/dev/null)

case $answer in
  *'"decision":"allow"'*)
    printf '%s' '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}' ;;
  *'"decision":"deny"'*)
    printf '%s' '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"You denied this in Claude Buddy.","interrupt":false}}}' ;;
esac
exit 0
