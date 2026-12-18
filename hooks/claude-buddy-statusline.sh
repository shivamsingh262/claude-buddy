#!/bin/bash
# Claude Buddy status line bridge for Claude Code.
#
# Claude Code runs this as its statusLine command, with the session's status JSON on stdin. It runs
# your own status line command (saved by install-hooks.sh in ~/.claude-buddy/statusline-chain) on
# the same input, so what you see is exactly what that command prints, and exits with its status.
# Without one, it prints a short line of its own: "62% context · $1.40".
#
# In the background it POSTs a few numbers to Claude Buddy on 127.0.0.1: the session_id, the share of
# the context window in use, the session's cost so far, and (on Pro and Max plans) how much of the
# account's 5-hour and weekly usage windows is spent, with their reset times. Numbers only, and only
# when they changed. It never prints anything else, and never fails because the app isn't running.
#
# Port: 47821, or the number in ~/.claude-buddy/port.

home=${CLAUDE_BUDDY_HOME:-$HOME/.claude-buddy}
port=47821
if [ -r "$home/port" ]; then
  read -r p < "$home/port"
  # Same rule as the app: a number from 1024 to 65535, otherwise the default.
  case $p in ''|*[!0-9]*) ;; *) [ "$p" -ge 1024 ] 2>/dev/null && [ "$p" -le 65535 ] && port=$p ;; esac
fi

# The x keeps $(...) from eating trailing newlines, so the chained command gets the input unchanged.
input=$(cat; printf x)
input=${input%x}

# Your status line command, verbatim (never this bridge itself, which would loop).
chain=''
if [ -s "$home/statusline-chain" ]; then
  chain=$(cat "$home/statusline-chain"; printf x)
  chain=${chain%x}
  case $chain in *claude-buddy-statusline.sh*) chain='' ;; esac
fi

# Sets sid, pct, cost and the usage windows from the input: the session id (only the characters ids use)
# and JSON numbers, each left empty when absent, null or not a number. h5/d7 are the 5-hour and weekly
# windows' share used, h5r/d7r their reset times (epoch seconds). jq if installed, else plutil (macOS 12+).
read_fields() {
  local LC_ALL=C num='^[0-9]+([.][0-9]+)?([eE][-+]?[0-9]+)?$' v f
  sid='' pct='' cost='' h5='' h5r='' d7='' d7r=''
  if command -v jq >/dev/null 2>&1; then
    IFS='|' read -r sid pct cost h5 h5r d7 d7r < <(printf '%s' "$input" | jq -r '
      def num: if type == "number" then tostring else "" end;
      [(.session_id | strings) // "", (.context_window.used_percentage | num), (.cost.total_cost_usd | num),
       (.rate_limits.five_hour.used_percentage | num), (.rate_limits.five_hour.resets_at | num),
       (.rate_limits.seven_day.used_percentage | num), (.rate_limits.seven_day.resets_at | num)] | join("|")' 2>/dev/null)
  elif [ -x /usr/bin/plutil ]; then
    sid=$(printf '%s' "$input" | /usr/bin/plutil -extract session_id raw -expect string -o - - 2>/dev/null)
    for f in "pct context_window.used_percentage" "cost cost.total_cost_usd" \
             "h5 rate_limits.five_hour.used_percentage" "h5r rate_limits.five_hour.resets_at" \
             "d7 rate_limits.seven_day.used_percentage" "d7r rate_limits.seven_day.resets_at"; do
      v=$(printf '%s' "$input" | /usr/bin/plutil -extract "${f#* }" raw -o - - 2>/dev/null)
      printf -v "${f%% *}" '%s' "$v"
    done
  fi
  sid=${sid//[^A-Za-z0-9._-]/}
  for v in pct cost h5 h5r d7 d7r; do
    # (printf -v with an empty format assigns nothing in macOS's bash 3.2, hence the %s.)
    [[ ${!v} =~ $num ]] || printf -v "$v" '%s' ''
  done
}

# POSTs the numbers, unless they're the same as the last ones the app took for this session (the
# status line refreshes after every message, often with nothing new). In the background, with no
# output, so it can't slow the status line down.
post() {
  {
    [ -n "$sid" ] && [ ${#sid} -le 256 ] && [ -n "$pct$cost$h5$d7" ] || exit 0
    body="{\"session_id\":\"$sid\"${pct:+,\"context_percent\":$pct}${cost:+,\"cost_usd\":$cost}"
    body="$body${h5:+,\"five_hour_percent\":$h5}${h5:+${h5r:+,\"five_hour_resets_at\":$h5r}}"
    body="$body${d7:+,\"seven_day_percent\":$d7}${d7:+${d7r:+,\"seven_day_resets_at\":$d7r}}}"
    # Your own temp folder (macOS gives each user one); without one, every refresh is sent.
    cache=${TMPDIR:+${TMPDIR%/}/claude-buddy-statusline}
    last=''
    [ -n "$cache" ] && [ -r "$cache/$sid" ] && read -r last < "$cache/$sid"
    [ "$last" = "$body" ] && exit 0
    printf '%s' "$body" | curl -sf -o /dev/null --connect-timeout 0.5 --max-time 2 \
        -H 'Content-Type: application/json' -H 'Expect:' \
        --data-binary @- "http://127.0.0.1:$port/status" &&
      [ -n "$cache" ] && mkdir -p "$cache" && printf '%s\n' "$body" > "$cache/$sid"
  } </dev/null >/dev/null 2>&1 &
}

if [ -n "$chain" ]; then
  # Parse in the background too, so your status line comes out as fast as it would without us.
  { read_fields; post; } </dev/null >/dev/null 2>&1 &
  printf '%s' "$input" | /bin/sh -c "$chain"
  exit
fi

read_fields
post
line=''
[ -n "$pct" ] && line=$(LC_ALL=C printf '%.0f%% context' "$pct" 2>/dev/null)
[ -n "$cost" ] && line="${line:+$line · }$(LC_ALL=C printf '$%.2f' "$cost" 2>/dev/null)"
[ -n "$line" ] && printf '%s\n' "$line"
exit 0
