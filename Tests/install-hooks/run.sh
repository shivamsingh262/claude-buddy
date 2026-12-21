#!/usr/bin/env bash
# Runs scripts/install-hooks.sh (and uninstall-hooks.sh) against each sample settings file here,
# with HOME pointed at a temp dir so your real ~/.claude/settings.json is never touched.
#
# Checks that the install adds exactly one entry per event, only adds lines (existing hooks, keys
# and formatting are kept; the one exception is an existing statusLine's command, which becomes the
# bridge), backs up the original, changes nothing the second time, and that uninstalling gives back
# the original file byte for byte. Then the status line bridge itself: it passes your status line
# through unchanged, and prints a short line of its own when there was none.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/claude-buddy-test.XXXXXX")
trap 'rm -rf "$SCRATCH"' EXIT

failures=0
fail() { echo "  FAIL: $*"; failures=$((failures + 1)); }

# run <home> <script> [args...]: runs a script as if $HOME were <home>, without a terminal.
run() {
  local home=$1 script=$2; shift 2
  env -u CLAUDE_SETTINGS -u CLAUDE_BUDDY_HOME HOME="$home" TMPDIR="$SCRATCH" \
    "$ROOT/scripts/$script" "$@" </dev/null >>"$home/log" 2>&1
}

backups() { ls "$1/.claude" 2>/dev/null | grep -c 'claude-buddy-backup' || true; }

check_install() { # check_install <name> <fixture or "">
  local name=$1 fixture=$2
  local home="$SCRATCH/$name" settings
  settings="$home/.claude/settings.json"
  mkdir -p "$home"
  [[ -n $fixture ]] && { mkdir -p "$home/.claude"; cp "$fixture" "$settings"; }
  echo "$name"

  run "$home" install-hooks.sh --dry-run || fail "dry run exited $?"
  if [[ -n $fixture ]]; then cmp -s "$settings" "$fixture" || fail "dry run changed settings"
  else [[ ! -e $settings ]] || fail "dry run created settings"; fi
  [[ ! -e $home/.claude-buddy ]] || fail "dry run installed the hook script"

  run "$home" install-hooks.sh --yes || { fail "install exited $? (see below)"; cat "$home/log"; return; }
  [[ -x $home/.claude-buddy/claude-buddy-hook.sh ]] || fail "hook script not installed"
  [[ -x $home/.claude-buddy/claude-buddy-statusline.sh ]] || fail "status line bridge not installed"
  local bridge="$home/.claude-buddy/claude-buddy-statusline.sh" original=""
  [[ -n $fixture ]] && original=$(jq -j '.statusLine.command // ""' "$fixture")
  [[ $(jq -r '.statusLine.command' "$settings") == "$bridge" ]] || fail "statusLine doesn't run the bridge"
  [[ -e $home/.claude-buddy/statusline-chain ]] || fail "no statusline-chain saved"
  [[ "$(cat "$home/.claude-buddy/statusline-chain" 2>/dev/null)" == "$original" ]] ||
    fail "statusline-chain is '$(cat "$home/.claude-buddy/statusline-chain" 2>/dev/null)', expected '$original'"
  [[ -x $home/.claude-buddy/buddy-run ]] || fail "buddy-run not installed"

  local cmd="$home/.claude-buddy/claude-buddy-hook.sh" event count
  while read -r event; do
    count=$(jq --arg e "$event" --arg cmd "$cmd" \
      '[.hooks[$e][]?.hooks[]? | select(.command == $cmd and .type == "command" and .timeout == 5)] | length' "$settings")
    [[ $count == 1 ]] || fail "$event has $count Claude Buddy entries"
  done < "$ROOT/hooks/events.txt"

  if [[ -n $fixture ]]; then
    # Only additions: nothing of the original file is removed or rewritten.
    # (The statusLine command is the one line that may change.)
    if diff "$fixture" "$settings" | grep '^<' | grep -vq '"command" *: *"~/.claude/statusline.sh"'; then
      fail "install changed existing lines:"; diff "$fixture" "$settings" || true
    fi
    [[ $(backups "$home") == 1 ]] || fail "expected one backup, found $(backups "$home")"
    cmp -s "$fixture" "$(ls "$home"/.claude/*claude-buddy-backup*)" || fail "backup differs from original"
  fi

  cp "$settings" "$home/installed.json"
  local before; before=$(backups "$home")
  run "$home" install-hooks.sh --yes || fail "second install exited $?"
  cmp -s "$settings" "$home/installed.json" || fail "second install changed settings"
  [[ $(backups "$home") == "$before" ]] || fail "second install made another backup"

  run "$home" uninstall-hooks.sh --yes || fail "uninstall exited $?"
  [[ ! -e $home/.claude-buddy ]] || fail "uninstall left the hook script"
  if [[ -s $fixture ]]; then
    cmp -s "$settings" "$fixture" || { fail "uninstall didn't restore the original:"; diff "$fixture" "$settings" || true; }
  else
    [[ $(jq -c . "$settings") == "{}" ]] || fail "uninstall left $(jq -c . "$settings")"
  fi
}

for fixture in "$HERE"/*.json; do
  check_install "$(basename "$fixture" .json)" "$fixture"
done
check_install "no-settings-file" ""

# The opt-in approval hook: a second PermissionRequest entry, only with --with-approvals.
echo "with-approvals"
fixture="$HERE/existing-hooks.json"
home="$SCRATCH/approvals"
settings="$home/.claude/settings.json"
mkdir -p "$home/.claude"
cp "$fixture" "$settings"
approve_cmd="$home/.claude-buddy/claude-buddy-approve.sh"
approve_entries() { jq --arg cmd "$approve_cmd" '[.hooks.PermissionRequest[]?.hooks[]? | select(.command == $cmd)] | length' "$settings"; }
run "$home" install-hooks.sh --yes || fail "plain install exited $?"
[[ $(approve_entries) == 0 ]] || fail "a plain install added the approval hook"
[[ ! -e $approve_cmd ]] || fail "a plain install copied the approval script"
run "$home" install-hooks.sh --yes --with-approvals --dry-run || fail "dry run exited $?"
[[ $(approve_entries) == 0 && ! -e $approve_cmd ]] || fail "dry run changed something"
run "$home" install-hooks.sh --yes --with-approvals || fail "install with approvals exited $?"
[[ $(approve_entries) == 1 ]] || fail "expected one approval entry, found $(approve_entries)"
[[ $(jq --arg cmd "$approve_cmd" '[.hooks.PermissionRequest[]?.hooks[]? | select(.command == $cmd and .type == "command" and .timeout == 150)] | length' "$settings") == 1 ]] ||
  fail "the approval entry isn't a command with a 150 s timeout"
[[ $(jq --arg cmd "$home/.claude-buddy/claude-buddy-hook.sh" '[.hooks.PermissionRequest[]?.hooks[]? | select(.command == $cmd)] | length' "$settings") == 1 ]] ||
  fail "the normal hook is not still there exactly once"
[[ -x $approve_cmd ]] || fail "approval script not installed"
cmp -s "$ROOT/hooks/claude-buddy-approve.sh" "$approve_cmd" || fail "installed approval script differs from the repo's"
cp "$settings" "$home/with-approvals.json"
run "$home" install-hooks.sh --yes --with-approvals || fail "second install exited $?"
cmp -s "$settings" "$home/with-approvals.json" || fail "installing twice changed settings"
# Without the flag, an installed approval hook is kept, and its script refreshed.
echo '# stale' > "$approve_cmd"
run "$home" install-hooks.sh --yes || fail "plain install after approvals exited $?"
cmp -s "$settings" "$home/with-approvals.json" || fail "a plain install removed or changed the approval entry"
cmp -s "$ROOT/hooks/claude-buddy-approve.sh" "$approve_cmd" || fail "approval script wasn't refreshed"
run "$home" uninstall-hooks.sh --yes || fail "uninstall exited $?"
[[ ! -e $home/.claude-buddy ]] || fail "uninstall left $(ls "$home/.claude-buddy")"
cmp -s "$settings" "$fixture" || { fail "uninstall didn't restore the original:"; diff "$fixture" "$settings" || true; }

# Someone else's PermissionRequest hook stays, and comes back untouched.
home="$SCRATCH/approvals-other"
settings="$home/.claude/settings.json"
mkdir -p "$home/.claude"
jq -n '{hooks: {PermissionRequest: [{matcher: "Bash", hooks: [{type: "command", command: "my-guard.sh"}]}]}}' > "$settings"
cp "$settings" "$home/original.json"
run "$home" install-hooks.sh --yes --with-approvals --no-status-line || fail "install exited $?"
[[ $(jq '[.hooks.PermissionRequest[] | select(.matcher == "Bash" and .hooks[0].command == "my-guard.sh")] | length' "$settings") == 1 ]] ||
  fail "the existing PermissionRequest hook was changed"
[[ $(jq '[.hooks.PermissionRequest[].hooks[]] | length' "$settings") == 3 ]] || fail "expected the guard, the hook and the approver"
run "$home" uninstall-hooks.sh --yes || fail "uninstall exited $?"
cmp -s "$settings" "$home/original.json" || { fail "uninstall didn't restore the original:"; diff "$home/original.json" "$settings" || true; }

# The bridge, run as Claude Code would: status JSON on stdin, from an installed home. Its POST goes
# to a port nothing should be listening on, so a running Claude Buddy never sees these.
STATUS='{"session_id":"abc-123","cwd":"/tmp","model":{"display_name":"Opus"},"cost":{"total_cost_usd":1.4},"context_window":{"used_percentage":62.4,"current_usage":null}}'
bridge_home() { # bridge_home <name> <fixture or "">: installs into a fresh home, prints its path
  local home="$SCRATCH/$1"
  mkdir -p "$home/.claude" "$home/.claude-buddy"
  [[ -n $2 ]] && cp "$2" "$home/.claude/settings.json"
  echo 65531 > "$home/.claude-buddy/port"
  run "$home" install-hooks.sh --yes || fail "$1: install exited $?"
  echo "$home"
}
bridge() { # bridge <home> [stdin]: runs the installed bridge; prints its output, then "|exit <status>"
  printf '%s' "${2-$STATUS}" | env -u CLAUDE_BUDDY_HOME HOME="$1" TMPDIR="$SCRATCH" \
    "$1/.claude-buddy/claude-buddy-statusline.sh" 2>&1
  printf '|exit %s' "$?"
}

echo "bridge-chains-your-status-line"
home=$(bridge_home bridge-chain "$HERE/statusline.json")
# A status line with colours, no final newline, and a non-zero exit; it also echoes what it read.
cat > "$home/.claude/statusline.sh" <<'SCRIPT'
#!/bin/bash
input=$(cat)
printf '\033[36m%s\033[0m · %s\n\tsecond line' "$(printf '%s' "$input" | jq -r .model.display_name)" "${#input}"
exit 3
SCRIPT
chmod 755 "$home/.claude/statusline.sh"
direct=$(printf '%s' "$STATUS" | HOME="$home" "$home/.claude/statusline.sh"; printf '|exit %s' "$?")
[[ $(bridge "$home") == "$direct" ]] || fail "bridge output differs: $(bridge "$home" | od -c | head -3) vs $(printf '%s' "$direct" | od -c | head -3)"
[[ $(jq '.statusLine.padding' "$home/.claude/settings.json") == 2 ]] || fail "statusLine padding lost"

echo "bridge-without-a-status-line"
home=$(bridge_home bridge-none "")
[[ $(bridge "$home") == $'62% context · $1.40\n|exit 0' ]] || fail "expected the short line, got: $(bridge "$home")"
[[ $(bridge "$home" '{"session_id":"x","context_window":{"used_percentage":null}}') == "|exit 0" ]] ||
  fail "expected nothing for an early status, got: $(bridge "$home" '{"session_id":"x"}')"
[[ $(bridge "$home" 'not json') == "|exit 0" ]] || fail "expected nothing for bad input"
# Without jq: plutil reads the same fields.
nojq="$SCRATCH/nojq-bin"
mkdir -p "$nojq"
for tool in cat curl mkdir printf; do ln -sf "$(command -v "$tool")" "$nojq/$tool"; done
out=$(printf '%s' "$STATUS" | env -u CLAUDE_BUDDY_HOME HOME="$home" TMPDIR="$SCRATCH" PATH="$nojq" \
  /bin/bash "$home/.claude-buddy/claude-buddy-statusline.sh" 2>&1)
[[ $out == '62% context · $1.40' ]] || fail "without jq, got: $out"

echo "status-line-left-alone"
home="$SCRATCH/no-status-line"
mkdir -p "$home/.claude"
cp "$HERE/statusline.json" "$home/.claude/settings.json"
run "$home" install-hooks.sh --yes --no-status-line || fail "install exited $?"
# shellcheck disable=SC2088  # the command as written in settings.json, ~ and all
[[ $(jq -r '.statusLine.command' "$home/.claude/settings.json") == '~/.claude/statusline.sh' ]] ||
  fail "--no-status-line changed the statusLine"

echo "uninstall-without-saved-command"
home=$(bridge_home lost-chain "$HERE/statusline.json")
rm "$home/.claude-buddy/statusline-chain"
run "$home" uninstall-hooks.sh --yes || fail "uninstall exited $?"
[[ $(jq -c '.statusLine' "$home/.claude/settings.json") == null ]] || fail "statusLine left pointing at a removed bridge"
grep -q "No saved status line command" "$home/log" || fail "no warning about the missing statusline-chain"

echo "invalid-json"
home="$SCRATCH/invalid"
mkdir -p "$home/.claude"
printf '{"hooks": [' > "$home/.claude/settings.json"
if run "$home" install-hooks.sh --yes; then fail "install accepted invalid JSON"; fi
[[ $(cat "$home/.claude/settings.json") == '{"hooks": [' ]] || fail "invalid settings were modified"

if (( failures )); then
  echo "install-hooks: $failures failure(s)"
  exit 1
fi
echo "install-hooks: all passed"
