#!/usr/bin/env bash
# Removes Claude Buddy's hooks from your global Claude Code settings (~/.claude/settings.json).
#
#   scripts/uninstall-hooks.sh            show the diff, ask, then back up and apply
#   scripts/uninstall-hooks.sh --dry-run  only show the diff
#   scripts/uninstall-hooks.sh --yes      apply without asking
#
# Only hook entries that run claude-buddy-hook.sh (or the opt-in claude-buddy-approve.sh) are removed, along with any event lists that
# become empty as a result. Everything else stays exactly as it is. ~/.claude-buddy/claude-buddy-hook.sh
# (and buddy-run beside it) is deleted too. A statusLine running the status line bridge gets your
# own command back (or is removed, if the install added it), and the bridge is deleted.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/lib-settings.sh"
source "$ROOT/scripts/lib-statusline.sh"

remove_hook() {
  if [[ -e $HOOK_DEST ]]; then
    rm "$HOOK_DEST"
    echo "Removed: $HOOK_DEST"
  fi
  if [[ -e $APPROVE_DEST ]]; then
    rm "$APPROVE_DEST"
    echo "Removed: $APPROVE_DEST"
  fi
  statusline_remove
  rm -f "$BUDDY_HOME/buddy-run"
  rmdir "$BUDDY_HOME" 2>/dev/null || true   # only if empty (a custom port file is kept)
}

if [[ ! -s $SETTINGS ]]; then
  echo "No $SETTINGS, so there are no hooks to remove."
  $DRY_RUN || remove_hook
  exit 0
fi

jq --arg marker "$HOOK_MARKER|$APPROVE_MARKER" '
  def ours: (.command? // "") | test($marker);
  if (.hooks // {}) | any(.[]; any(.[]; any(.hooks[]?; ours))) then
    .hooks |= with_entries(
      if any(.value[]; any(.hooks[]?; ours)) then
        .value |= map(
          if any(.hooks[]?; ours) then (.hooks |= map(select(ours | not))) | select(.hooks | length > 0)
          else . end)
        | select(.value | length > 0)
      else . end)
    | if .hooks == {} then del(.hooks) else . end
  else . end
' "$SETTINGS" | statusline_uninstall_filter | format_like_settings > "$WORK/new.json"

if cmp -s "$SETTINGS" "$WORK/new.json"; then
  echo "Claude Buddy's hooks aren't in $SETTINGS."
  $DRY_RUN || remove_hook
  exit 0
fi

statusline_warn_unsaved
show_diff "$WORK/new.json"
if $DRY_RUN; then
  echo "Dry run: nothing was changed."
  exit 0
fi
if ! confirm "Remove these entries?"; then
  echo "Nothing was changed."
  exit 1
fi

write_settings "$WORK/new.json"
remove_hook
echo
echo "Done. Restart running Claude Code sessions to drop the hooks there too."
