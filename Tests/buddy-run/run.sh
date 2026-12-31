#!/usr/bin/env bash
# Tests scripts/buddy-run with HOME pointed at a temp dir, so your real ~/.claude-buddy is never read.
#
# Checks that the command's exit status, stdin, stdout and stderr pass through unchanged, that it
# returns at once when the app isn't running (the port file names a port nobody listens on), that
# it dies of the same signal as the command, and, with nc standing in for the app, which events
# it sends: a job's start and end, its exit code, and never more of the command line than its name.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
RUN="$ROOT/scripts/buddy-run"
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/claude-buddy-run-test.XXXXXX")
# The listener is a loop around nc: kill the nc too, or it outlives the test.
trap '[[ -n $listener ]] && { pkill -P "$listener"; kill "$listener"; } 2>/dev/null; rm -rf "$SCRATCH"' EXIT
listener=''

failures=0
fail() { echo "  FAIL: $*"; failures=$((failures + 1)); }

# A port nothing listens on, for HOME/.claude-buddy/port.
port=''
for _ in 1 2 3 4 5 6 7 8 9 10; do
  p=$((40000 + RANDOM % 9000))
  if ! curl -s --max-time 1 "http://127.0.0.1:$p/" >/dev/null 2>&1; then port=$p; break; fi
done
[[ -n $port ]] || { echo "buddy-run: no free port found"; exit 1; }
mkdir -p "$SCRATCH/home/.claude-buddy"
echo "$port" > "$SCRATCH/home/.claude-buddy/port"

# br [args...]: buddy-run with the scratch HOME, showing every job at once.
br() { HOME="$SCRATCH/home" BUDDY_RUN_MIN_SECONDS=0 "$RUN" "$@"; }

echo "exit status"
br true; [[ $? == 0 ]] || fail "true didn't exit 0"
br false; [[ $? == 1 ]] || fail "false didn't exit 1"
br sh -c 'exit 7'; s=$?; [[ $s == 7 ]] || fail "exit 7 came back as $s"
br no-such-command-here 2>/dev/null; s=$?; [[ $s == 127 ]] || fail "a missing command exited $s, not 127"
br 2>/dev/null; s=$?; [[ $s == 2 ]] || fail "no command exited $s, not 2"

echo "stdin, stdout, stderr"
[[ $(printf 'one\ntwo\n' | br cat) == $'one\ntwo' ]] || fail "stdin didn't reach the command, or stdout didn't come back"
[[ $(br sh -c 'echo out; echo err >&2' 2>&1 >/dev/null) == err ]] || fail "stderr didn't come back alone"
[[ $(br sh -c 'read -r line; echo "got $line"' <<< hello) == "got hello" ]] || fail "a command reading stdin didn't get it"
[[ -z $(br true 2>&1) ]] || fail "buddy-run printed something of its own"

echo "without the app"
start=$SECONDS
br sleep 1
(( SECONDS - start <= 2 )) || fail "took $((SECONDS - start)) s for a 1 s command with the app not running"

echo "signals"
# Its own process group, as a terminal's foreground job would be, so INT reaches the command too.
{
set -m
HOME="$SCRATCH/home" BUDDY_RUN_MIN_SECONDS=0 "$RUN" sleep 31 & pid=$!
sleep 0.5
kill -INT -- "-$pid"
wait "$pid"; s=$?
[[ $s == 130 ]] || fail "ctrl-C: exited $s, not 130 (killed by INT)"
HOME="$SCRATCH/home" BUDDY_RUN_MIN_SECONDS=0 "$RUN" sleep 32 & pid=$!
sleep 0.5
kill -TERM "$pid"   # buddy-run only: it passes TERM on
wait "$pid"; s=$?
[[ $s == 143 ]] || fail "TERM to buddy-run: exited $s, not 143"
set +m
} 2>/dev/null   # the shell's "Interrupt" and "Terminated" job notices
sleep 1
pgrep -U "$(id -u)" -f '^sleep 3[12]$' >/dev/null && fail "the command outlived buddy-run: $(pgrep -lf '^sleep 3[12]$')"

echo "events"
# nc takes one request at a time, so events must come a moment apart: the start goes at 0 s.
log="$SCRATCH/requests"
(while nc -l 127.0.0.1 "$port" >> "$log" 2>/dev/null; do echo >> "$log"; done) 2>/dev/null &
listener=$!
disown "$listener"
sleep 1
# TERM_PROGRAM set, so a terminal header goes out even without a tty (as on CI, where curl drops empty headers).
TERM_PROGRAM=Apple_Terminal br sh -c 'sleep 1.5; exit 3' secret-token --password=hunter2; s=$?
[[ $s == 3 ]] || fail "exit 3 came back as $s"
sleep 1.5
grep -q '"hook_event_name":"UserPromptSubmit"' "$log" || fail "no start event"
grep -q '"hook_event_name":"StopFailure"' "$log" || fail "no StopFailure for a failed job"
grep -q '"exit_code":3' "$log" || fail "no exit code"
grep -q '"kind":"job"' "$log" || fail "no kind"
grep -q '"command":"sh"' "$log" || fail "the job isn't named after its program"
grep -q 'X-Term-Program: Apple_Terminal' "$log" || fail "no terminal headers"
grep -q 'secret-token\|hunter2' "$log" && fail "arguments were sent"
: > "$log"
HOME="$SCRATCH/home" BUDDY_RUN_MIN_SECONDS=2 "$RUN" sh -c 'sleep 0.5; exit 4'
sleep 1
[[ -s $log ]] && fail "a job shorter than BUDDY_RUN_MIN_SECONDS was shown: $(cat "$log")"
br --name "deploy staging" sh -c 'sleep 1.5'
sleep 1.5
grep -q '"command":"deploy staging"' "$log" || fail "--name didn't name the job"
grep -q '"hook_event_name":"Stop"' "$log" || fail "no Stop for a job that exited 0"
grep -q '"exit_code":0' "$log" || fail "no exit code 0"
: > "$log"
{
set -m
br sh -c 'sleep 30' & pid=$!
sleep 1.5
kill -INT -- "-$pid"
wait "$pid"
set +m
} 2>/dev/null
sleep 1
grep -q '"hook_event_name":"SessionEnd"' "$log" || fail "no SessionEnd for a job stopped with ctrl-C"
grep -q '"hook_event_name":"Stop' "$log" && fail "a job stopped with ctrl-C was reported as done or failed"

if (( failures )); then
  echo "buddy-run: $failures failure(s)"
  exit 1
fi
echo "buddy-run: all passed"
