# shellcheck shell=bash disable=SC2034  # the variables set here are used by the scripts that source this
# Shared by install-hooks.sh and uninstall-hooks.sh. Not meant to be run directly.
#
# Environment overrides (used by the tests; you normally don't need them):
#   CLAUDE_SETTINGS     settings file to edit   (default ~/.claude/settings.json)
#   CLAUDE_BUDDY_HOME   where the hook is kept  (default ~/.claude-buddy)

SETTINGS="${CLAUDE_SETTINGS:-$HOME/.claude/settings.json}"
BUDDY_HOME="${CLAUDE_BUDDY_HOME:-$HOME/.claude-buddy}"
HOOK_DEST="$BUDDY_HOME/claude-buddy-hook.sh"
# The opt-in approval hook (--with-approvals): answers permission prompts from the buddy's Allow and Deny.
APPROVE_DEST="$BUDDY_HOME/claude-buddy-approve.sh"
# Every entry we add runs a command ending in one of these names; uninstall removes exactly those.
HOOK_MARKER='claude-buddy-hook\.sh'
APPROVE_MARKER='claude-buddy-approve\.sh'

DRY_RUN=false
YES=false
STATUS_LINE=true   # --no-status-line: leave statusLine alone (see lib-statusline.sh)
APPROVALS=false    # --with-approvals: also add the approval hook (install-hooks.sh only)
for arg in "$@"; do
  case $arg in
    --dry-run) DRY_RUN=true ;;
    --yes|-y)  YES=true ;;
    --no-status-line) STATUS_LINE=false ;;
    --with-approvals) APPROVALS=true ;;
    -h|--help) sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $arg (try --help)" >&2; exit 2 ;;
  esac
done

command -v jq >/dev/null || { echo "jq is required (it ships with macOS 15+, or: brew install jq)" >&2; exit 1; }

if [[ -s $SETTINGS ]] && ! jq -e 'type == "object" and ((.hooks // {}) | type == "object")' "$SETTINGS" >/dev/null 2>&1; then
  echo "$SETTINGS isn't a valid settings object, so it was left untouched. Please fix it first." >&2
  exit 1
fi

WORK=$(mktemp -d "${TMPDIR:-/tmp}/claude-buddy.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

# The current settings, or {} if there is no file yet.
current_settings() {
  if [[ -s $SETTINGS ]]; then cat "$SETTINGS"; else echo '{}'; fi
}

# Formats the JSON on stdin the way $SETTINGS is already formatted (key order, "key" : value,
# escaped slashes, final newline), so the diff shows only real changes.
format_like_settings() {
  local sort=() out
  if [[ -s $SETTINGS ]] && [[ "$(jq -S . "$SETTINGS")" == "$(jq . "$SETTINGS")" ]]; then sort=(-S); fi
  out=$(jq ${sort[@]+"${sort[@]}"} .)   # bash 3.2: empty arrays trip set -u
  if [[ -s $SETTINGS ]] && grep -q '" : ' "$SETTINGS"; then
    out=$(printf '%s\n' "$out" | perl -pe 's/^(\s*"(?:[^"\\]|\\.)*"): /$1 : /')
  fi
  if [[ -s $SETTINGS ]] && grep -q '\\/' "$SETTINGS"; then
    out=${out//\//\\/}   # JSON has slashes only inside strings, so this is safe
  fi
  if [[ -s $SETTINGS ]] && [[ -n "$(tail -c1 "$SETTINGS")" ]]; then
    printf '%s' "$out"
  else
    printf '%s\n' "$out"
  fi
}

show_diff() { # show_diff <candidate>
  local old="$WORK/current.json"
  if [[ -e $SETTINGS ]]; then cp "$SETTINGS" "$old"; else : > "$old"; fi
  echo "Changes to $SETTINGS:"
  echo
  if [[ -t 1 ]]; then
    diff -u --label "settings.json (now)" --label "settings.json (after)" "$old" "$1" |
      sed -e $'s/^+.*/\033[32m&\033[0m/' -e $'s/^-.*/\033[31m&\033[0m/' -e $'s/^@@.*/\033[36m&\033[0m/' || true
  else
    diff -u --label "settings.json (now)" --label "settings.json (after)" "$old" "$1" || true
  fi
  echo
}

confirm() { # confirm <question>; true when the user agrees (or --yes)
  $YES && return 0
  local answer=""
  if ! read -r -p "$1 [y/N] " answer </dev/tty 2>/dev/null; then
    echo
    echo "No terminal to ask on. Review with --dry-run, then re-run with --yes to apply."
    return 1
  fi
  [[ $answer == [yY]* ]]
}

# Backs up $SETTINGS, then replaces it with <candidate> in one step (through a symlink, if any).
write_settings() { # write_settings <candidate>
  local target backup tmp
  target=$SETTINGS
  [[ -L $SETTINGS ]] && target=$(realpath "$SETTINGS")
  mkdir -p "$(dirname "$target")"
  if [[ -e $target ]]; then
    backup="$target.claude-buddy-backup-$(date +%Y%m%d-%H%M%S)"
    cp -p "$target" "$backup"
    echo "Backup saved: $backup"
  fi
  tmp="$target.claude-buddy-tmp.$$"
  cat "$1" > "$tmp"
  [[ -e $target ]] && chmod "$(stat -f %Lp "$target")" "$tmp"
  mv "$tmp" "$target"
  echo "Updated: $SETTINGS"
}
