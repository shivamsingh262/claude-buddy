#!/usr/bin/env bash
# Adds Claude Buddy's hooks to your global Claude Code settings (~/.claude/settings.json).
#
#   scripts/install-hooks.sh            show the diff, ask, then back up and apply
#   scripts/install-hooks.sh --dry-run  only show the diff
#   scripts/install-hooks.sh --yes      apply without asking
#   scripts/install-hooks.sh --no-status-line  only the hooks, not the status line bridge
#   scripts/install-hooks.sh --with-approvals  also let the buddy answer permission prompts (opt-in)
#
# Your existing settings and hooks are kept: one entry is added per event (see hooks/events.txt),
# each running ~/.claude-buddy/claude-buddy-hook.sh (buddy-run is copied there too).
# Running it again changes nothing.
# The statusLine command becomes ~/.claude-buddy/claude-buddy-statusline.sh, which runs your own
# status line command (saved in ~/.claude-buddy/statusline-chain) and reports context and cost.
# --with-approvals adds a second PermissionRequest hook, ~/.claude-buddy/claude-buddy-approve.sh. It waits
# (up to 150 s) for you to click Allow Once or Deny on the buddy, which you also have to turn on in the
# app's Settings; Claude Code's own prompt in the terminal stays open and works as always. Once added,
# later runs keep it up to date without the flag.
# Undo with scripts/uninstall-hooks.sh.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/lib-settings.sh"
source "$ROOT/scripts/lib-statusline.sh"

events=$(jq -R -s -c 'split("\n") | map(select(length > 0))' "$ROOT/hooks/events.txt")

current_settings | jq --arg cmd "$HOOK_DEST" --arg marker "$HOOK_MARKER" --argjson events "$events" \
    --arg approveCmd "$APPROVE_DEST" --arg approveMarker "$APPROVE_MARKER" --argjson approvals "$APPROVALS" '
  def ours: (.command? // "") | test($marker);
  def approver: (.command? // "") | test($approveMarker);
  .hooks = (.hooks // {})
  | reduce $events[] as $event (.;
      if ((.hooks[$event] // []) | any(.[]; any(.hooks[]?; ours))) then .
      else .hooks[$event] = ((.hooks[$event] // []) + [{hooks: [{type: "command", command: $cmd, timeout: 5}]}])
      end)
  | if $approvals and ((.hooks.PermissionRequest // []) | any(.[]; any(.hooks[]?; approver)) | not) then
      .hooks.PermissionRequest = ((.hooks.PermissionRequest // []) + [{hooks: [{type: "command", command: $approveCmd, timeout: 150}]}])
    else . end
' | statusline_install_filter | format_like_settings > "$WORK/new.json"

install_hook() {
  mkdir -p "$BUDDY_HOME"
  cp "$ROOT/hooks/claude-buddy-hook.sh" "$HOOK_DEST"
  chmod 755 "$HOOK_DEST"
  echo "Hook script: $HOOK_DEST"
  # Kept up to date once it's been installed, flag or not.
  if $APPROVALS || [[ -e $APPROVE_DEST ]]; then
    cp "$ROOT/hooks/claude-buddy-approve.sh" "$APPROVE_DEST"
    chmod 755 "$APPROVE_DEST"
    echo "Approval hook: $APPROVE_DEST"
  fi
  statusline_copy
  # buddy-run (watch any command) uses the hook beside it.
  cp "$ROOT/scripts/buddy-run" "$BUDDY_HOME/buddy-run"
  chmod 755 "$BUDDY_HOME/buddy-run"
}

if [[ -e $SETTINGS ]] && cmp -s "$SETTINGS" "$WORK/new.json"; then
  echo "Claude Buddy's hooks are already in $SETTINGS."
  $DRY_RUN || install_hook   # refresh the copy in case the script changed
  exit 0
fi

show_diff "$WORK/new.json"
if $DRY_RUN; then
  echo "Dry run: nothing was changed."
  exit 0
fi
if ! confirm "Apply these changes?"; then
  echo "Nothing was changed."
  exit 1
fi

install_hook
statusline_save_chain "$WORK/new.json"
write_settings "$WORK/new.json"
echo
echo "Done. New Claude Code sessions will report to Claude Buddy; restart sessions that are already running."
if $APPROVALS; then
  echo "To use the approval hook, turn on Settings > Advanced > Approve From the Buddy in Claude Buddy."
fi
