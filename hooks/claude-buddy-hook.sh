#!/bin/bash
# Claude Buddy hook for Claude Code.
#
# Reads the hook JSON from stdin, keeps only the fields the app needs, adds which terminal (and tab)
# the session runs in as headers, and POSTs it to Claude Buddy on 127.0.0.1. The POST runs in the
# background, and the script always exits 0 with no output, so it never slows down or breaks
# Claude Code, even if the app isn't running.
#
# Port: 47821, or the number in ~/.claude-buddy/port.

port=47821
if [ -r "$HOME/.claude-buddy/port" ]; then
  read -r p < "$HOME/.claude-buddy/port"
  # Same rule as the app: a number from 1024 to 65535, otherwise the default.
  case $p in ''|*[!0-9]*) ;; *) [ "$p" -ge 1024 ] 2>/dev/null && [ "$p" -le 65535 ] && port=$p ;; esac
fi

payload=$(cat)

# Prints "key":"value" for a string field, with the value escaped for JSON; fails if it's missing,
# null or not a string. Only used without jq: plutil (macOS 12+) can read JSON and print one value.
string_field() {
  local v
  # -n drops plutil's trailing newline; the x keeps $(...) from eating newlines that are in the value.
  v=$(printf '%s' "$payload" | /usr/bin/plutil -extract "$1" raw -expect string -n -o - - 2>/dev/null && printf x) || return 1
  v=${v%x}
  v=${v//\\/\\\\}
  v=${v//\"/\\\"}
  v=${v//$'\n'/\\n}
  v=${v//$'\r'/\\r}
  v=${v//$'\t'/\\t}
  v=${v//[$'\001'-$'\037']/}   # any other control character (JSON forbids them raw)
  printf '"%s":"%s"' "$1" "$v"
}

# Prints "key":123 for an integer field (a job's exit_code), like string_field.
int_field() {
  local v
  v=$(printf '%s' "$payload" | /usr/bin/plutil -extract "$1" raw -expect integer -n -o - - 2>/dev/null) || return 1
  case $v in ''|*[!0-9-]*) return 1 ;; esac
  printf '"%s":%s' "$1" "$v"
}

# Prints the branch checked out in directory $1, from the nearest .git/HEAD above it, without
# running git. In a worktree (or submodule) .git is a file pointing at the real git directory.
# Fails outside a repository and on a detached HEAD.
git_branch() {
  local dir=$1 git='' head
  while :; do
    if [ -f "$dir/.git" ]; then
      read -r git < "$dir/.git" || true
      git=${git#gitdir: }
      case $git in /*) ;; ?*) git=$dir/$git ;; esac
      break
    elif [ -d "$dir/.git" ]; then
      git=$dir/.git
      break
    fi
    case $dir in /|'') return 1 ;; esac
    dir=${dir%/*}
    dir=${dir:-/}
  done
  read -r head < "$git/HEAD" 2>/dev/null || return 1
  case $head in 'ref: refs/heads/'?*) ;; *) return 1 ;; esac
  head=${head#ref: refs/heads/}
  printf '%s' "${head//[^A-Za-z0-9._\/+-]/}"   # the characters branch names normally use; nothing to escape
}

# Prints a string field's value as is, to check against a pattern; fails if it's missing, null or
# not a string. Only used without jq.
raw_field() {
  printf '%s' "$payload" | /usr/bin/plutil -extract "$1" raw -expect string -n -o - - 2>/dev/null
}

# Without jq: the short fields derived from the payload, each after a comma. Only values matching
# a strict pattern, and counts, are sent; never the text they're found in. (jq does the same below.)
#   tool_use_id             which tool call a PreToolUse or PostToolUse is about
#   error, limit_resets     on StopFailure: the error type ("rate_limit"), and the reset time
#                           ("3:45pm", "Mon 12:00am") from the error's "· resets 3:45pm"
#   todo_done, todo_total   on PostToolUse for TodoWrite: how many todos are completed, of how many.
#                           That takes one plutil per todo, so a list of over 50 sends nothing
#   task_id                 on TaskCreated and TaskCompleted (the TaskCreate/TaskUpdate tools): which
#                           task, so the app can count them. Never its subject or description
signal_fields() {
  local event v re n i done=0
  event=$(raw_field hook_event_name) || return 0
  re='^[A-Za-z0-9_-]{1,64}$'
  v=$(raw_field tool_use_id) && [[ $v =~ $re ]] && printf ',"tool_use_id":"%s"' "$v"
  case $event in
    StopFailure)
      re='^[a-z_]{1,40}$'
      v=$(raw_field error) && [[ $v =~ $re ]] && printf ',"error":"%s"' "$v"
      re='resets (((Mon|Tue|Wed|Thu|Fri|Sat|Sun) )?[0-9]{1,2}(:[0-9]{2})?[ap]m)'
      v=$(raw_field last_assistant_message) && [[ $v =~ $re ]] && printf ',"limit_resets":"%s"' "${BASH_REMATCH[1]}"
      ;;
    TaskCreated|TaskCompleted)
      # The id is a string ("1"); an integer is accepted too, and sent as a string.
      v=$(raw_field task_id || printf '%s' "$payload" | /usr/bin/plutil -extract task_id raw -expect integer -n -o - - 2>/dev/null) &&
        [[ $v =~ $re ]] && printf ',"task_id":"%s"' "$v"
      ;;
    PostToolUse)
      [ "$(raw_field tool_name)" = TodoWrite ] || return 0
      # "raw" on an array prints how many items it has.
      n=$(printf '%s' "$payload" | /usr/bin/plutil -extract tool_input.todos raw -expect array -o - - 2>/dev/null) || return 0
      case $n in ''|*[!0-9]*) return 0 ;; esac
      [ "$n" -le 50 ] || return 0
      for ((i = 0; i < n; i++)); do
        [ "$(raw_field "tool_input.todos.$i.status")" = completed ] && done=$((done + 1))
      done
      printf ',"todo_done":%d,"todo_total":%d' "$done" "$n"
      ;;
  esac
  return 0
}

# Prints only the fields the app needs, as one JSON object, or nothing if they can't be read.
# Prompts, tool inputs and tool output never leave the hook: the raw payload is never sent.
# $1 is the git branch, added as git_branch when set.
trimmed() {
  if command -v jq >/dev/null 2>&1; then
    printf '%s' "$payload" | jq -c --arg branch "$1" \
      '{hook_event_name, session_id, cwd, notification_type, message, tool_name, agent_id, agent_type, source}
       + (if $branch == "" then {} else {git_branch: $branch} end)
       + ({tool_use_id} | with_entries(select(.value | strings | test("^[A-Za-z0-9_-]{1,64}$"))))
       + (if .hook_event_name == "StopFailure" then
            ({error} | with_entries(select(.value | strings | test("^[a-z_]{1,40}$"))))
            + ((.last_assistant_message | strings
                | capture("resets (?<t>((Mon|Tue|Wed|Thu|Fri|Sat|Sun) )?[0-9]{1,2}(:[0-9]{2})?[ap]m)")
                | {limit_resets: .t}) // {})
          else {} end)
       + (if .hook_event_name == "TaskCreated" or .hook_event_name == "TaskCompleted" then
            ({task_id: (.task_id | if type == "number" then tostring else . end)}
              | with_entries(select(.value | strings | test("^[A-Za-z0-9_-]{1,64}$"))))
          else {} end)
       + (if .hook_event_name == "PostToolUse" and .tool_name == "TodoWrite" and (.tool_input.todos | type) == "array" then
            {todo_done: ([.tool_input.todos[] | select(type == "object" and .status == "completed")] | length),
             todo_total: (.tool_input.todos | length)}
          else {} end)
       + (if .kind == "job" then {kind, command, exit_code} else {} end)'
    return
  fi
  local LC_ALL=C json field f   # C: the escaping above works on bytes, leaving UTF-8 untouched
  json=$(string_field hook_event_name) && field=$(string_field session_id) || return 1
  json="$json,$field"
  for f in cwd notification_type message tool_name agent_id agent_type source; do
    field=$(string_field "$f") && json="$json,$field"
  done
  [ -n "$1" ] && json="$json,\"git_branch\":\"$1\""
  json="$json$(signal_fields)"
  # buddy-run's jobs (see scripts/buddy-run): what ran, and how it exited.
  field=$(string_field kind) && json="$json,$field" && for f in command exit_code; do
    field=$(string_field "$f" || int_field "$f") && json="$json,$field"
  done
  printf '{%s}' "$json"
}

{
  # The terminal's tty: the hook's stdin is a pipe and Claude Code runs hooks without one, so walk
  # up to the nearest ancestor (the claude process) that has a controlling terminal.
  tty='' pid=$PPID
  for _ in 1 2 3 4 5 6; do
    read -r t pid < <(ps -o tty=,ppid= -p "$pid" 2>/dev/null)
    case $t in ttys[0-9]*) tty=/dev/$t; break ;; esac
    case $pid in ''|*[!0-9]*|0|1) break ;; esac
  done
  # Header values: keep only characters these IDs use, so nothing odd reaches the request.
  ok='[^A-Za-z0-9._:-]'
  iterm=${ITERM_SESSION_ID:-} program=${TERM_PROGRAM:-} bundle=${__CFBundleIdentifier:-} pane=${WEZTERM_PANE:-}
  surface=${CMUX_SURFACE_ID:-}

  # The session's folder, matched straight out of the JSON (a path with quotes or escapes is skipped),
  # so naming the branch costs no extra process.
  branch=''
  re='"cwd"[[:space:]]*:[[:space:]]*"(/[^"\\]*)"'
  [[ $payload =~ $re ]] && branch=$(git_branch "${BASH_REMATCH[1]}")

  body=$(trimmed "$branch") && [ -n "$body" ] &&
  printf '%s' "$body" | curl -s -o /dev/null --connect-timeout 0.5 --max-time 2 \
      -H 'Content-Type: application/json' -H 'Expect:' \
      -H "X-ITerm-Session-Id: ${iterm//$ok/}" \
      -H "X-Term-Program: ${program//$ok/}" \
      -H "X-Terminal-Bundle-Id: ${bundle//$ok/}" \
      -H "X-TTY: $tty" \
      -H "X-WezTerm-Pane: ${pane//$ok/}" \
      -H "X-Cmux-Surface-Id: ${surface//$ok/}" \
      --data-binary @- "http://127.0.0.1:$port/event"
} </dev/null >/dev/null 2>&1 &

exit 0
