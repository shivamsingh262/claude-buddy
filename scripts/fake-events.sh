#!/usr/bin/env bash
# Sends fake Claude Code hook events to Claude Buddy, so you can see every state without Claude Code.
# Events go through the real hook script (hooks/claude-buddy-hook.sh), exactly as Claude Code sends them.
#
#   scripts/fake-events.sh demo                 walk one session through every state
#   scripts/fake-events.sh multi                three sessions at once (badge + priority)
#   scripts/fake-events.sh parallel [project]   four subagents start, then stop one by one (mini clones)
#   scripts/fake-events.sh background [project] two subagents outlive the turn, then finish after "Done!"
#   scripts/fake-events.sh branches             two sessions in one repository, on different branches
#   scripts/fake-events.sh limit [project]      a usage limit: "Limit · back at …", then it lifts by itself
#   scripts/fake-events.sh long-tool [project]  a Bash call that runs for a while ("Running Bash · 1m")
#   scripts/fake-events.sh todos [project]      a todo list ticked off item by item ("3/5" in the list)
#   scripts/fake-events.sh tasks [project]      a task list (TaskCreate/TaskUpdate) ticked off ("3/5" in the list)
#   scripts/fake-events.sh interrupts [project] press Esc mid-turn, then deny a permission prompt: calm at once
#   scripts/fake-events.sh ask-approval [project] [command]
#                                               a permission prompt with Allow and Deny on the buddy (turn on
#                                               Settings > Advanced > Approve From the Buddy first); waits for your click
#   scripts/fake-events.sh usage [project]      context filling up and cost rising (status line bridge)
#   scripts/fake-events.sh limits [project]     the account's 5-hour and weekly usage climbing: the list's "5h 72%",
#                                               orange, red, and a heads-up at 90%
#   scripts/fake-events.sh context [project] [percent] [cost] [5h percent] [7d percent]
#                                               one status line refresh (default 85, 2.40, no usage windows)
#   scripts/fake-events.sh job                  a buddy-run job that works for 8 s, then fails
#   scripts/fake-events.sh <command> [project]  send a single event
#
# Commands: start, working, attention, approve, ask-approval, fail, finished, waiting, error, end, clear, status,
#           agent-start, agent-stop, compact, compacted, resume, limited, unlimited, tool-start, tool-end,
#           interrupt, task-create, task-done
#   limited = StopFailure on a usage limit (rate_limit); unlimited = the limit lifting (quota_auto_resume_fired)
#   tool-start/tool-end = a Bash call starting (PreToolUse) and finishing (PostToolUse)
#   interrupt = the turn cut short with Esc (Interrupt; Stop doesn't fire for that)
#   task-create/task-done [project] [id] = TaskCreated / TaskCompleted for a task (id defaults to "1")
#   attention = permission prompt for Bash; approve = that Bash call finishing (PostToolUse);
#   fail = that Bash call approved but failing (PostToolUseFailure)
#   ask-approval [project] [command] = the prompt with the real approval hook, which waits for your click
#   agent-start/agent-stop [project] [id] = a subagent starting/finishing (id defaults to "agent-1")
#   compact = PreCompact ("Compacting…"); compacted = PostCompact; resume = SessionStart (resume)
# [project] defaults to "demo-app"; each project name is its own fake session.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HOOK="$ROOT/hooks/claude-buddy-hook.sh"
PORT=$(cat "$HOME/.claude-buddy/port" 2>/dev/null || echo 47821)
BASE="http://127.0.0.1:$PORT"

# The hook is silent by design, so check the app is up first to give a useful error.
if ! curl -s --max-time 2 "$BASE/health" >/dev/null; then
  echo "Claude Buddy isn't reachable on port $PORT. Is it running? (scripts/build.sh --run)" >&2
  exit 1
fi

# Where fake sessions run; `branches` points it at a folder with a fake .git, for the hook to read.
CWD=${CWD:-}

send() { # send <hook_event_name> <project> [extra json fields]
  local event=$1 project=$2 extra=${3:-}
  printf '{"hook_event_name":"%s","session_id":"fake-%s","cwd":"%s"%s}' \
    "$event" "$project" "${CWD:-$HOME/projects/$project}" "${extra:+,$extra}" | "$HOOK"
  sleep 0.15   # the hook posts in the background; keep events in order
  echo "→ $event ($project)"
}

# The real approval hook, as Claude Code runs it: the prompt's event, then the hook waits for your answer.
ask_approval() { # ask_approval <project> <command>
  local payload answer
  payload=$(jq -n -c --arg id "fake-$1" --arg cwd "${CWD:-$HOME/projects/$1}" --arg command "$2" \
    '{hook_event_name: "PermissionRequest", session_id: $id, cwd: $cwd, tool_name: "Bash", tool_input: {command: $command}}')
  printf '%s' "$payload" | "$HOOK"
  sleep 0.15
  echo "→ PermissionRequest ($1): answer on the buddy…"
  answer=$(printf '%s' "$payload" | "$ROOT/hooks/claude-buddy-approve.sh")
  case $answer in
    *'"behavior":"allow"'*) echo "← allowed"; send PostToolUse "$1" '"tool_name":"Bash","tool_response":{"stdout":""}' ;;
    *'"behavior":"deny"'*)  echo "← denied" ;;
    *)                      echo "← no decision (the terminal decides)" ;;
  esac
}

single() { # single <command> <project> [agent id]
  case $1 in
    start)     send SessionStart "$2" '"source":"startup"' ;;
    working)   send UserPromptSubmit "$2" '"prompt":"refactor the parser"' ;;
    finished)  send Stop "$2" ;;
    attention) send PermissionRequest "$2" '"tool_name":"Bash","tool_input":{"command":"rm -rf build"}'
               send Notification "$2" '"notification_type":"permission_prompt","message":"Claude needs your permission to use Bash"' ;;
    approve)   send PostToolUse "$2" '"tool_name":"Bash","tool_response":{"stdout":""}' ;;
    ask-approval) ask_approval "$2" "${3:-rm -rf build && echo done}" ;;
    fail)      send PostToolUseFailure "$2" '"tool_name":"Bash","error":"Exit code 1","is_interrupt":false' ;;
    compact)   send PreCompact "$2" '"trigger":"auto","custom_instructions":null' ;;
    compacted) send PostCompact "$2" '"trigger":"auto","compact_summary":"…"'
               send SessionStart "$2" '"source":"compact"' ;;
    resume)    send SessionStart "$2" '"source":"resume"' ;;
    waiting)   send Notification "$2" '"notification_type":"idle_prompt","message":"Claude is waiting for your input"' ;;
    error)     send StopFailure "$2" '"error":"server_error","last_assistant_message":"API Error: 500"' ;;
    limited)   send StopFailure "$2" "\"error\":\"rate_limit\",\"last_assistant_message\":\"You've hit your session limit · resets $(date -v+2H '+%-I%p' | tr 'APM' 'apm')\"" ;;
    unlimited) send Notification "$2" '"notification_type":"quota_auto_resume_fired","message":"Continuing"' ;;
    tool-start) send PreToolUse "$2" '"tool_name":"Bash","tool_use_id":"toolu_fake1","tool_input":{"command":"npm test"}' ;;
    tool-end)  send PostToolUse "$2" '"tool_name":"Bash","tool_use_id":"toolu_fake1","tool_response":{"stdout":""}' ;;
    interrupt) send Interrupt "$2" '"reason":"stop"' ;;
    task-create) send TaskCreated "$2" "\"task_id\":\"${3:-1}\",\"task_subject\":\"Fake task ${3:-1}\"" ;;
    task-done)   send TaskCompleted "$2" "\"task_id\":\"${3:-1}\",\"task_subject\":\"Fake task ${3:-1}\"" ;;
    end)       send SessionEnd "$2" '"reason":"other"' ;;
    agent-start) send SubagentStart "$2" "\"agent_id\":\"${3:-agent-1}\",\"agent_type\":\"Explore\"" ;;
    agent-stop)  send SubagentStop "$2" "\"agent_id\":\"${3:-agent-1}\",\"agent_type\":\"Explore\",\"last_assistant_message\":\"done\"" ;;
    *) echo "unknown command: $1" >&2; exit 2 ;;
  esac
}

# statusline <project> <percent> <cost> [5-hour percent] [weekly percent]: a status line refresh, through
# the real status line bridge (hooks/claude-buddy-statusline.sh), with the account's usage windows when
# given (the 5-hour one resets in 2 hours, the weekly one in 3 days). It runs from a scratch home holding
# only the port, so your own status line command isn't run, and without TMPDIR, so every refresh is sent
# (none is skipped as already sent by an earlier run).
statusline() {
  [[ -n ${STATUS_HOME:-} ]] || {
    STATUS_HOME=$(mktemp -d "${TMPDIR:-/tmp}/claude-buddy-fake.XXXXXX")
    trap 'rm -rf "$STATUS_HOME"' EXIT
    echo "$PORT" > "$STATUS_HOME/port"
  }
  local limits='' five='' week=''
  [[ -z ${4:-} ]] || five="\"five_hour\":{\"used_percentage\":$4,\"resets_at\":$(date -v+2H +%s)}"
  [[ -z ${5:-} ]] || week="\"seven_day\":{\"used_percentage\":$5,\"resets_at\":$(date -v+3d +%s)}"
  [[ -z $five$week ]] || limits=",\"rate_limits\":{$five${five:+${week:+,}}$week}"
  printf '{"session_id":"fake-%s","cwd":"%s","model":{"display_name":"Opus"},"cost":{"total_cost_usd":%s},"context_window":{"used_percentage":%s}%s}' \
    "$1" "${CWD:-$HOME/projects/$1}" "$3" "$2" "$limits" |
    CLAUDE_BUDDY_HOME=$STATUS_HOME TMPDIR='' "$ROOT/hooks/claude-buddy-statusline.sh" >/dev/null
  sleep 0.15   # the bridge posts in the background
  echo "→ status line: $2% context, \$$3${4:+, 5h $4%}${5:+, 7d $5%} ($1)"
}

pause() { echo "   …$1"; sleep "$2"; }

cmd=${1:-demo}
project=${2:-demo-app}
agent=${3:-agent-1}

case $cmd in
  demo)
    single start "$project";     pause "idle: sleepy, occasional z" 6
    single working "$project";   pause "working: focused, typing dots" 6
    single finished "$project";  pause "finished: celebration, then 'Done!'" 6
    single working "$project";   pause "working again" 3
    single attention "$project"; pause "needs attention: waving, 'Need you! · Bash'" 7
    single approve "$project";   pause "approved in the terminal: working again" 3
    single compact "$project";   pause "compacting: a quiet 'Compacting…' bubble" 4
    single compacted "$project"; pause "compacted: working again" 3
    single error "$project";     pause "error: 'Oops!'" 6
    single end "$project";       echo "done: session ended, back to idle"
    ;;
  multi)
    single working alpha;        pause "alpha working" 3
    single working beta;         single working gamma; pause "three working" 3
    single finished beta;        pause "beta done (badge 1)" 4
    single attention gamma;      pause "gamma needs you, outranks beta (badge 2)" 6
    echo "Click the buddy to acknowledge the top session; run '$0 clear' to reset."
    ;;
  parallel)
    single start "$project"      # revives the session if `clear` just ended it
    single working "$project";   pause "working" 2
    for i in 1 2 3 4; do
      single agent-start "$project" "agent-$i"; pause "subagent $i pops out" 0.8
    done
    pause "three minis and '+1'" 4
    for i in 2 4 1 3; do
      single agent-stop "$project" "agent-$i"; pause "subagent $i hops back in" 1.5
    done
    single finished "$project";  echo "done: celebration as usual"
    ;;
  background)
    single start "$project"
    single working "$project";   pause "working" 2
    for i in 1 2 3; do
      single agent-start "$project" "agent-$i"; pause "subagent $i pops out" 0.8
    done
    single agent-stop "$project" agent-1; pause "subagent 1 (foreground) hops back in" 1.5
    single finished "$project";  pause "'Done!': minis 2 and 3 stay out, swaying under a spinner" 6
    single agent-stop "$project" agent-2; pause "background subagent 2 hops back in" 2
    single agent-stop "$project" agent-3; echo "done: the last background subagent hops back in"
    ;;
  branches)
    # A repository on "main" and a worktree of it on "fix/login", both folders named "shop".
    repo=$(mktemp -d "${TMPDIR:-/tmp}/claude-buddy-fake.XXXXXX")
    mkdir -p "$repo/shop/.git/worktrees/shop" "$repo/worktrees/shop"
    echo 'ref: refs/heads/main' > "$repo/shop/.git/HEAD"
    echo 'ref: refs/heads/fix/login' > "$repo/shop/.git/worktrees/shop/HEAD"
    echo "gitdir: $repo/shop/.git/worktrees/shop" > "$repo/worktrees/shop/.git"
    CWD=$repo/shop single working shop-main
    CWD=$repo/worktrees/shop single working shop-fix
    CWD=$repo/shop single working shop-main-2
    pause "three 'shop' sessions: · main (1), · main (2), · fix/login" 6
    CWD=$repo/worktrees/shop single attention shop-fix
    pause "'Need you! · Bash' for shop · fix/login" 6
    for p in shop-main shop-fix shop-main-2; do single end "$p" >/dev/null; done
    rm -rf "$repo"
    echo "done: sessions ended"
    ;;
  limit)
    single start "$project"
    single working "$project";   pause "working" 3
    single limited "$project";   pause "usage limit: dozing under 'Limit · back at …' (not 'Oops!')" 8
    single unlimited "$project"; pause "the limit lifted and Claude Code continued: working" 3
    single finished "$project";  echo "done"
    ;;
  long-tool)
    single start "$project"
    single working "$project"
    single tool-start "$project"; pause "Bash running; hover the buddy: 'Working', then 'Running Bash · <1m' after 30 s" 40
    single tool-end "$project";   pause "Bash finished: 'Working · 1m' again" 3
    single finished "$project";   echo "done"
    ;;
  todos)
    single start "$project"
    single working "$project"
    for done in 0 1 2 3 4 5; do
      todos=''
      for i in 1 2 3 4 5; do
        status=pending; (( i <= done )) && status=completed; (( i == done + 1 )) && status=in_progress
        todos+="${todos:+,}{\"content\":\"Step $i\",\"status\":\"$status\",\"activeForm\":\"Doing step $i\"}"
      done
      send PostToolUse "$project" "\"tool_name\":\"TodoWrite\",\"tool_input\":{\"todos\":[$todos]}"
      pause "hover the buddy: $done/5 in the session list" 2
    done
    single finished "$project";  echo "done: 'Done · 5/5'"
    ;;
  tasks)
    single start "$project"
    single working "$project"
    for i in 1 2 3 4 5; do single task-create "$project" "$i"; done
    pause "hover the buddy: 0/5 in the session list" 2
    for i in 1 2 3 4 5; do
      single task-done "$project" "$i"
      pause "hover the buddy: $i/5 in the session list" 2
    done
    single finished "$project";  echo "done: 'Done · 5/5'"
    ;;
  interrupts)
    single start "$project"
    single working "$project"
    single tool-start "$project"; pause "Working" 3
    single interrupt "$project";  pause "you pressed Esc: the buddy dozes at once (not 'Done!', and no sound)" 4
    single working "$project"
    single attention "$project";  pause "'Need you!' for a Bash prompt" 4
    single interrupt "$project";  echo "done: you answered 'no': the buddy calms down at once, without waiting for the idle prompt"
    ;;
  usage)
    single start "$project"
    single working "$project"
    statusline "$project" 35 0.42; pause "hover the buddy: its row says '35% · \$0.42'" 4
    statusline "$project" 68 1.85; pause "filling up" 3
    statusline "$project" 84 3.10; pause "past 80%: a context gauge at the buddy's top left" 5
    statusline "$project" 96 5.60; pause "96%: the gauge turns red; past a \$5 cap (Settings › Alerts › Cost) a '\$' coin too" 6
    single finished "$project";   pause "'Done!': the gauge gives way, the coin stays" 5
    single working "$project"
    statusline "$project" 22 5.70; echo "done: compacted, the context is back down"
    ;;
  limits)
    single start "$project"
    single working "$project"
    statusline "$project" 20 0.30 35 12;  pause "hover the buddy: '5h 35% · 7d 12%' at the top of the list" 4
    statusline "$project" 25 0.55 72 14;  pause "72%" 3
    statusline "$project" 30 0.80 83 15;  pause "past 80%: the figures turn orange" 4
    statusline "$project" 34 1.05 91 16;  pause "past 90%: a bubble over the buddy ('5-hour limit: 91% used') once, and a notification if enabled" 9
    statusline "$project" 38 1.30 92 16;  pause "no second warning in the same window" 3
    statusline "$project" 41 1.60 96 17;  pause "past 95%: red" 4
    single finished "$project";           echo "done"
    ;;
  context)
    statusline "$project" "${3:-85}" "${4:-2.40}" "${5:-}" "${6:-}"
    ;;
  job)
    # A real buddy-run, so the job carries this terminal and folder like any other.
    echo "→ buddy-run --name \"make test\": working after 3 s, then 'Oops!' (exit 2)"
    "$ROOT/scripts/buddy-run" --name "make test" sh -c 'sleep 8; exit 2' || true
    echo "done: click the job to jump back here; once seen, it leaves the list"
    ;;
  status)
    curl -s "$BASE/sessions"; echo
    ;;
  clear)
    for p in demo-app alpha beta gamma "$project"; do single end "$p" >/dev/null; done
    echo "cleared fake sessions"
    ;;
  *)
    single "$cmd" "$project" "$agent"
    ;;
esac
