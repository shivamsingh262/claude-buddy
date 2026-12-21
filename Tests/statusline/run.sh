#!/usr/bin/env bash
# Runs hooks/claude-buddy-statusline.sh on sample status line input and checks the body it would POST:
# the session id, the context share, the cost, and the account's 5-hour and weekly usage windows are
# there when they're numbers; nothing else from the input (the model, folders, the transcript path) is,
# and what isn't a number is left out. Each input goes through both paths: with jq, and with jq hidden
# from PATH (plutil).
#
# Nothing is sent anywhere: `curl` on the bridge's PATH is a stand-in that writes the body to a file,
# and the bridge's home (its port file, the saved status line) is a temp dir.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BRIDGE="$ROOT/hooks/claude-buddy-statusline.sh"
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/claude-buddy-statusline-test.XXXXXX")
trap 'rm -rf "$SCRATCH"' EXIT

failures=0
fail() { echo "  FAIL: $*"; failures=$((failures + 1)); }

# A bin folder holding only what the bridge runs, and a curl that saves the request body.
make_bin() { # make_bin <dir> <with jq: yes/no>
  mkdir -p "$1"
  for tool in cat mkdir; do ln -s "$(command -v "$tool")" "$1/$tool"; done
  [[ $2 == yes ]] && ln -s "$(command -v jq)" "$1/jq"
  cat > "$1/curl" <<'CURL'
#!/bin/bash
/bin/cat > "$BODY_FILE.tmp" && /bin/mv "$BODY_FILE.tmp" "$BODY_FILE"
CURL
  chmod +x "$1/curl"
}

# run <bin dir> <input> [tmpdir]: what the bridge would POST for the input (empty if nothing), and what
# it prints, after a "---" line. A tmpdir makes it remember what it sent, as it does on a Mac.
run() {
  local out="$SCRATCH/body.$RANDOM" printed
  printed=$(printf '%s' "$2" | env -i HOME="$SCRATCH/home" PATH="$1" BODY_FILE="$out" CLAUDE_BUDDY_HOME="$SCRATCH/home/.claude-buddy" \
    ${3:+TMPDIR="$3"} /bin/bash "$BRIDGE")
  # The POST happens in the background: give it a moment to arrive (or not).
  for _ in $(seq 20); do [[ -e $out ]] && break; sleep 0.1; done
  [[ -e $out ]] && /bin/cat "$out"
  printf '\n---\n%s' "$printed"
}
body() { run "$@" | sed -n '1,/^---$/p' | sed '$d'; }
printed() { run "$@" | sed -n '/^---$/,$p' | sed '1d'; }

# check <name> <input> <jq test that must be true of the body> [text that must not appear]...
check() {
  local name=$1 input=$2 test=$3 b secret mode
  shift 3
  for mode in jq plutil; do
    [[ $mode == jq && $have_jq == no ]] && continue
    b=$(body "$SCRATCH/bin-$mode" "$input")
    if [[ -z $b ]]; then fail "$name ($mode): nothing sent"; continue; fi
    jq -e "$test" <<<"$b" >/dev/null 2>&1 || fail "$name ($mode): expected $test in $b"
    for secret in "$@"; do
      [[ $b != *"$secret"* ]] || fail "$name ($mode): \"$secret\" left the bridge: $b"
    done
  done
}

# nothing <name> <input>: the bridge sends nothing.
nothing() {
  local b mode
  for mode in jq plutil; do
    [[ $mode == jq && $have_jq == no ]] && continue
    b=$(body "$SCRATCH/bin-$mode" "$2")
    [[ -z $b ]] || fail "$1 ($mode): expected nothing, sent $b"
  done
}

mkdir -p "$SCRATCH/home/.claude-buddy"
have_jq=no
command -v jq >/dev/null && have_jq=yes
[[ $have_jq == yes ]] || echo "  (jq not installed: checking the plutil path only)"
[[ $have_jq == yes ]] && make_bin "$SCRATCH/bin-jq" yes
make_bin "$SCRATCH/bin-plutil" no

echo "statusline"

SECRETS=(SECRET /Users/me transcript opus)
check "context and cost" '{"session_id":"s1","model":{"id":"claude-opus","display_name":"SECRET-opus"},
  "workspace":{"current_dir":"/Users/me/SECRET"},"transcript_path":"/Users/me/transcript.jsonl",
  "context_window":{"used_percentage":62.4},"cost":{"total_cost_usd":1.4}}' \
  '.session_id == "s1" and .context_percent == 62.4 and .cost_usd == 1.4 and (keys | length) == 3' "${SECRETS[@]}"

check "usage windows" '{"session_id":"s1","context_window":{"used_percentage":10},"cost":{"total_cost_usd":0.5},
  "rate_limits":{"five_hour":{"used_percentage":72.5,"resets_at":1766000000},
                 "seven_day":{"used_percentage":31,"resets_at":1766500000}}}' \
  '.context_percent == 10 and .five_hour_percent == 72.5 and .five_hour_resets_at == 1766000000
   and .seven_day_percent == 31 and .seven_day_resets_at == 1766500000'

check "usage windows alone are enough" '{"session_id":"s1","rate_limits":{"five_hour":{"used_percentage":5,"resets_at":1766000000}}}' \
  '.five_hour_percent == 5 and (has("seven_day_percent") | not) and (has("context_percent") | not)'

check "a window without a reset time" '{"session_id":"s1","rate_limits":{"seven_day":{"used_percentage":40}}}' \
  '.seven_day_percent == 40 and (has("seven_day_resets_at") | not)'

check "a reset time alone says nothing" '{"session_id":"s1","context_window":{"used_percentage":7},
  "rate_limits":{"five_hour":{"resets_at":1766000000}}}' \
  '.context_percent == 7 and (has("five_hour_resets_at") | not)'

check "what is not a number is left out" '{"session_id":"s1","context_window":{"used_percentage":50},
  "rate_limits":{"five_hour":{"used_percentage":"lots","resets_at":"SECRET-soon"},
                 "seven_day":{"used_percentage":null,"resets_at":true}}}' \
  '.context_percent == 50 and (keys | length) == 2' SECRET lots soon

nothing "no numbers at all" '{"session_id":"s1","context_window":{"used_percentage":null},"rate_limits":{}}'
nothing "no session id" '{"context_window":{"used_percentage":50},"rate_limits":{"five_hour":{"used_percentage":5}}}'
nothing "not json" 'not json'

# The status line your own command prints is left alone, and without one it's the short line only:
# usage windows never change the text.
for mode in jq plutil; do
  [[ $mode == jq && $have_jq == no ]] && continue
  out=$(printed "$SCRATCH/bin-$mode" '{"session_id":"s1","context_window":{"used_percentage":62},"cost":{"total_cost_usd":1.4},
    "rate_limits":{"five_hour":{"used_percentage":72,"resets_at":1766000000}}}')
  [[ $out == $'62% context · $1.40' ]] || fail "printed line ($mode): '$out'"
done

# Remembers what it sent: the same numbers aren't sent twice, changed ones are.
if [[ $have_jq == yes ]]; then
  cache="$SCRATCH/tmp"; mkdir -p "$cache"
  input='{"session_id":"s9","rate_limits":{"five_hour":{"used_percentage":50,"resets_at":1766000000}}}'
  [[ -n $(body "$SCRATCH/bin-jq" "$input" "$cache") ]] || fail "first report wasn't sent"
  [[ -z $(body "$SCRATCH/bin-jq" "$input" "$cache") ]] || fail "an unchanged report was sent again"
  [[ -n $(body "$SCRATCH/bin-jq" "${input/50/51}" "$cache") ]] || fail "a changed usage share wasn't sent"
fi

if (( failures > 0 )); then
  echo "statusline: $failures failure(s)"
  exit 1
fi
echo "statusline: all passed"
