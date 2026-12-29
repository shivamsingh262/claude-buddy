# The Claude Buddy HTTP protocol

Claude Buddy is a small HTTP/1.1 server on `127.0.0.1`. The hook script (`hooks/claude-buddy-hook.sh`) POSTs Claude Code's hook events to it, the status line bridge (`hooks/claude-buddy-statusline.sh`) each session's context and cost, and status bars and other tools read the state back. Everything here is enough to write another front end (a tray app for Linux or Windows, say) that the same hook can talk to, or another client for a running buddy.

## Connection

- **Address:** `127.0.0.1` only, never another interface. Port **47821** by default; the number in `~/.claude-buddy/port` (1024–65535, one line) overrides it for both the app and the hook.
- **HTTP/1.1, one request per connection.** Every response carries `Connection: close` and the server closes the connection after it, except for `GET /events`, which stays open. There's no keep-alive, chunked encoding or TLS.
- **Limits:** headers up to 16 KB, bodies up to 256 KB (`413 Payload Too Large` above that, judged from `Content-Length` before the body is read). A connection that hasn't finished its request within 5 seconds is closed.
- `Expect: 100-continue` is answered with `100 Continue`, which is what curl waits for before sending a body over 1 KB.
- **Paths are matched exactly.** `/state?x=1` or `/state/` is a 404.

### Requests from web pages are refused

A web page can reach `127.0.0.1` from your browser, so the server refuses anything a browser would send:

- **Any request with an `Origin` header gets `403 Forbidden`**, on every endpoint, before anything else. Browsers send it on every cross-site request, including `fetch()` and `EventSource`.
- `POST /event`, `POST /status` and `POST /approve` need `Content-Type: application/json` (`415 Unsupported Media Type` otherwise). A page can only send that after a CORS preflight (`OPTIONS`), which is never answered with permission.

So the endpoints are for local programs (curl, scripts, native apps), not for web pages. A reimplementation should keep both rules.

## Endpoints

| Method and path | Response |
|---|---|
| `POST /event` | `204 No Content`: a hook event, see below |
| `POST /status` | `204 No Content`: a session's context and cost, from the status line bridge (below) |
| `POST /approve` | held open until you answer: `200` with `{"decision":"allow"}` or `{"decision":"deny"}`, or `204 No Content` for no decision. A permission prompt to approve from the buddy (opt-in, below) |
| `GET /health` | `200`, `text/plain`, body `ok` |
| `GET /state` | `200`, `application/json`: what the buddy shows, compact (below) |
| `GET /events` | `200`, `text/event-stream`: the same JSON as `/state`, pushed on every change (below) |
| `GET /sessions` | `200`, `application/json`: a fuller, pretty-printed summary for debugging. Its fields may change; integrations should use `/state` |
| anything else | `404 Not Found` |

Errors have an empty `text/plain` body: `400 Bad Request` (malformed request or event), `403`, `404`, `413`, `415`, and `503 Service Unavailable` (too many `/events` clients, or too many `/approve` requests waiting).

## POST /event

```http
POST /event HTTP/1.1
Host: 127.0.0.1:47821
Content-Type: application/json
Content-Length: 80
X-Term-Program: iTerm.app
X-ITerm-Session-Id: w0t1p0:6C3B1E2A-0F4D-4E9A-9C1B-2D7E5F8A9B0C
X-TTY: /dev/ttys004

{"hook_event_name":"Stop","session_id":"0b6c5c0e","cwd":"/Users/me/code/parser"}
```

### Body

A JSON object: the [Claude Code hook payload](https://docs.claude.com/en/docs/claude-code/hooks), trimmed by the hook to these fields. Unknown fields are ignored, so sending the whole payload works too (but the hook doesn't, so that prompts and tool output never leave it).

| Field | Type | |
|---|---|---|
| `hook_event_name` | string, required, not empty | `SessionStart`, `UserPromptSubmit`, `PreToolUse`, `PermissionRequest`, `PostToolUse`, `PostToolUseFailure`, `Notification`, `SubagentStart`, `SubagentStop`, `Stop`, `StopFailure`, `Interrupt`, `TaskCreated`, `TaskCompleted`, `SessionEnd`. Others are accepted and only refresh the session |
| `session_id` | string, required, 1–256 characters | one Claude Code session |
| `cwd` | string | the session's directory; its last component is shown as the project |
| `notification_type` | string | on `Notification`; `idle_prompt` means "waiting for your input" |
| `message` | string | on `Notification`; also read for "waiting for your input" when `notification_type` is missing |
| `tool_name` | string | on `PreToolUse`, `PermissionRequest`, `PostToolUse` and `PostToolUseFailure`, to tell which tool a prompt was for, and name a long-running one |
| `agent_id` | string | on `SubagentStart`/`SubagentStop`, and on any hook fired inside a subagent |
| `agent_type` | string | the subagent's name, e.g. `Explore` |
| `tool_use_id` | string, `[A-Za-z0-9_-]{1,64}` | on `PreToolUse`, `PostToolUse` and `PostToolUseFailure`: which tool call, to time the ones still running (`PreToolUse` without its `PostToolUse` yet) |
| `error` | string, `[a-z_]{1,40}` | on `StopFailure` only: the error type. `rate_limit` is a usage limit (the session rests, see below); anything else (`overloaded`, `server_error`, …) is *Oops!* |
| `limit_resets` | string | on `StopFailure`: when a usage limit resets, as Claude Code wrote it in the error (`… · resets 3:45pm`): `3:45pm`, `12am` or `Mon 12:00am`. Anything else is ignored |
| `todo_done`, `todo_total` | integers | on `PostToolUse` for `TodoWrite`: how many todos are `completed`, and how many there are. The hook counts them; the todos' text never leaves it |
| `task_id` | string, `[A-Za-z0-9_-]{1,64}` | on `TaskCreated` and `TaskCompleted` (Claude Code's `TaskCreate`/`TaskUpdate` tools): which task. The app counts the ids it has seen and the ones completed, and shows them like a todo list. The task's subject and description never leave the hook |

`tool_use_id` and `error` are copied from Claude Code's payload; `limit_resets` and the todo counts are worked out by the hook. Each is sent only when it matches the pattern above, so `error` on `PostToolUseFailure` (the tool's error text) never is. A front end should check them again.

| `kind` | string | `job` for a command run with `buddy-run` (see [Jobs](#jobs)); absent for Claude Code |
| `command` | string | a job's name, e.g. `make test` |
| `exit_code` | number | how a job's command exited, on its `Stop` (0) or `StopFailure` |

`Interrupt` (Claude Code 2.1.335 or later) means something cut the main conversation's turn short (Esc, Ctrl-C, a denied permission prompt, a rewind). `Stop` doesn't fire for that, so a working session, or one at a permission prompt, goes idle: not finished, since nothing was. Background subagents carry on. Sessions that are finished, resting on a usage limit or showing an error don't change. Its `reason` isn't sent.

A body that isn't such an object, or is missing a required field, gets `400`. How events turn into states is described in the [README](../README.md#how-the-hook-works) and implemented in `Sources/ClaudeBuddy/Model/SessionStore.swift`.

### Terminal headers

All optional; they say which terminal (and tab) the session runs in, for click-to-focus. A value that doesn't match its pattern in full is dropped silently (the event is still accepted), because some of them are pasted into AppleScript source or passed as process arguments. A reimplementation that uses them should be at least as strict.

| Header | From | Must match |
|---|---|---|
| `X-ITerm-Session-Id` | `$ITERM_SESSION_ID` (`w0t1p0:<unique id>`; only the part after the colon is kept) | `[A-Za-z0-9-]{1,64}` |
| `X-Term-Program` | `$TERM_PROGRAM`, e.g. `iTerm.app`, `Apple_Terminal`, `WezTerm`, `ghostty`, `vscode`, `tmux` | `[A-Za-z0-9._-]{1,64}` |
| `X-Terminal-Bundle-Id` | `$__CFBundleIdentifier` (macOS: the app the terminal was launched from) | `[A-Za-z0-9.-]{1,128}`, and only used if it's a known terminal |
| `X-TTY` | the controlling terminal of the `claude` process | `/dev/ttys[0-9]{1,4}` |
| `X-WezTerm-Pane` | `$WEZTERM_PANE` | `[0-9]{1,9}` |
| `X-Cmux-Surface-Id` | `$CMUX_SURFACE_ID`: the UUID of cmux's terminal panel. Only used when the other headers say the terminal is cmux (below) | `[A-Fa-f0-9]{8}(-[A-Fa-f0-9]{4}){3}-[A-Fa-f0-9]{12}` |

cmux is built on Ghostty and sets `TERM_PROGRAM=ghostty`; what tells it apart is `X-Terminal-Bundle-Id: com.cmuxterm.app`. A surface id alone doesn't mean cmux, since programs started from a cmux shell can inherit it.

On another platform these would be different (a Windows Terminal or GNOME Terminal tab id, say); add new `X-` headers rather than reusing these with other formats.

### Jobs

`scripts/buddy-run` reports any command as a **job**. Jobs aren't a new kind of event: they reuse the session events, each marked `"kind":"job"`, with a `session_id` of their own (`job-<pid>-<time>`), and go through the same hook script, so they carry the same terminal headers and `git_branch`. An app that doesn't know about jobs shows them as ordinary sessions.

| Event | When |
|---|---|
| `UserPromptSubmit` | the command has run for `BUDDY_RUN_MIN_SECONDS` (3 by default; shorter commands send nothing at all), and again every 5 minutes as a heartbeat |
| `Stop` with `"exit_code":0` | it exited 0: *Done!* |
| `StopFailure` with `"exit_code":N` | it exited with N (128 + the signal number if a signal killed it): *Oops!* |
| `SessionEnd` with `"reason":"interrupted"` | buddy-run got INT, QUIT, TERM or HUP (you stopped it): the job is removed |

```json
{"hook_event_name":"StopFailure","session_id":"job-4821-1793025769","cwd":"/Users/me/code/api","kind":"job","command":"make test","exit_code":2}
```

`command` is the program's file name, plus the first argument only when that is a lowercase word (`[a-z][a-z_:-]{0,23}`, like `test` or `run`), or the name given with `--name`. Other arguments are never sent, since they may hold secrets. The app sanitizes it and cuts it to 40 characters.

The app treats a job like a session, except that: a `UserPromptSubmit` for a job that's already done or failed is ignored (the hook posts in the background, so the end can overtake the start); a job is removed once you've seen it done or failed (clicked it, or Mark All as Seen); and a working job with no event for 15 minutes is dropped (its buddy-run was killed without a word). In `/state`, every session has `"kind":"session"` or `"kind":"job"`; `/sessions` has a `job` object (`command`, `exit_code`), or `null`.

## POST /status

```http
POST /status HTTP/1.1
Host: 127.0.0.1:47821
Content-Type: application/json
Content-Length: 62

{"session_id":"0b6c5c0e","context_percent":62.4,"cost_usd":1.4}
```

Sent by `hooks/claude-buddy-statusline.sh`, which Claude Code runs as its [status line](https://code.claude.com/docs/en/statusline) after each message. Numbers only: nothing else from the status line's input leaves the bridge.

| Field | Type | |
|---|---|---|
| `session_id` | string, required, 1–256 characters | the same id the hook events carry |
| `context_percent` | number, 0–100 | Claude Code's `context_window.used_percentage` |
| `cost_usd` | number | Claude Code's `cost.total_cost_usd`: its estimate at list price, not your bill |
| `five_hour_percent`, `seven_day_percent` | number, 0–100 | Claude Code's `rate_limits.five_hour.used_percentage` and `rate_limits.seven_day.used_percentage`: how much of the account's usage windows is spent. Only on Pro and Max plans, and after a session's first reply |
| `five_hour_resets_at`, `seven_day_resets_at` | number | when that window resets (`resets_at`), in epoch seconds. Ignored unless its percentage is sent too, and unless it's a plausible time (2001–2100) |

Every number is optional (Claude Code reports no percentage early in a session). The usage windows belong to the account, not the session: the app keeps the newest report of each window, whichever session sent it, and treats a window as unknown once its reset time has passed. A report for a window leaves the other alone. One that's out of range or not a number is ignored, as if it were missing; a body that isn't an object with a `session_id` gets `400`. An update for a session the app hasn't had a hook event from is ignored, and an update never changes a session's state or `changed_at`. The bridge only sends when the numbers changed since the last update the app took.

## POST /approve

```http
POST /approve HTTP/1.1
Host: 127.0.0.1:47821
Content-Type: application/json
Content-Length: 96

{"session_id":"0b6c5c0e","tool_name":"Bash","summary":"rm -rf build && swift build","truncated":false}
```

Sent by `hooks/claude-buddy-approve.sh`, the opt-in second `PermissionRequest` hook (`scripts/install-hooks.sh --with-approvals`), to let you allow or deny a permission prompt with buttons on the buddy. Unlike every other endpoint it is **held open**: the response comes when you click, and the 5-second request timeout doesn't apply to it once the request has been read.

| Field | Type | |
|---|---|---|
| `session_id` | string, required, 1–256 characters | the id the hook events carry |
| `tool_name` | string, required, 1–100 characters | Claude Code's `tool_name` |
| `agent_id` | string | inside a subagent |
| `summary` | string | ONE line saying what the call does: the tool input's `command`, `file_path`, `path`, `url`, `pattern` or `query`, whichever comes first. Line breaks are shown as ` ⏎ `, control characters dropped. The app cleans it again and keeps at most 400 characters. Empty when the tool has none (a plan, an MCP tool's arguments); the rest of the tool input is never sent |
| `truncated` | boolean | the call was longer than 400 characters. The app won't offer Allow for it, since it can't be reviewed |

The answer:

- `200` with `{"decision":"allow"}` or `{"decision":"deny"}`: you clicked **Allow Once** or **Deny**. The hook turns it into Claude Code's `PermissionRequest` decision (`{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}`, or `deny` with a `message` and `"interrupt":false`).
- `204 No Content`: no decision. The app isn't set up for it (the setting is off, the buddy isn't on screen), you chose **Ask in Terminal**, 8 requests were already waiting, or two minutes passed. The hook prints nothing and exits 0, so Claude Code's own prompt decides.
- Closing the connection first (the hook was stopped, as Claude Code does when it quits) drops the card. Claude Code does *not* stop the hook when you answer in the terminal: the app releases it with `204` when the session's next event (`PostToolUse`, `PostToolUseFailure`, `Interrupt`, `Stop`, `StopFailure`, `SessionEnd` or `UserPromptSubmit`) arrives.

Pending requests are kept in memory only: not saved, not in `/state` or `/sessions`. There is deliberately no endpoint to decide a request; the only way to answer is the card. A body that isn't an object with a `session_id` and a `tool_name` gets `400`.

## GET /state

One line of JSON, keys sorted:

```json
{"background":0,"buddy":"Mochi the dumpling","error":false,"project":"parser","sessions":[{"background":0,"changed_at":"2026-10-25T09:41:07Z","error":false,"project":"parser","session_id":"0b6c5c0e-…","state":"attention","subagents":0},{"background":0,"changed_at":"2026-10-25T09:38:52Z","error":false,"project":"web","session_id":"9f2e…","state":"working","subagents":2}],"subagents":2,"top":"attention","waiting":1}
```

| Field | |
|---|---|
| `top` | what the buddy shows: the most urgent session's state. `idle`, `working`, `finished` (done) or `attention` (needs you), in increasing urgency. `idle` when there are no sessions |
| `error` | the top session stopped on an error (`StopFailure`); `top` is then `attention` and the buddy says *Oops!* |
| `limited` | the top session rests on a usage limit (`StopFailure` with `error` `rate_limit`); `top` is then `idle`, and the buddy dozes under *Limit · back at 3:45pm*. A limited session outranks other idle ones, but not working or waiting ones |
| `project` | the top session's project (last component of its `cwd`, or `unknown`), or `null` with no sessions |
| `waiting` | how many sessions are `finished` or `attention`: the red badge |
| `subagents` | running subagents over all sessions |
| `background` | how many of those run in the background (they outlived their turn) |
| `buddy` | the chosen buddy's name, e.g. `Mochi the dumpling` |
| `rate_limits` | the account's usage windows that haven't reset since they were reported: `{"five_hour": {"percent": 72.5, "resets_at": "2026-10-25T15:45:00Z"}, "seven_day": {…}}`, a window left out when unknown (`resets_at` is `null` without a reset time); `null` when none is known (an API plan, or no status line bridge) |
| `sessions` | every tracked session, most recently changed first: `session_id`, `project`, `state`, `error`, `subagents` (running count), `background` (how many of those run in the background) and `changed_at` (ISO 8601, UTC: when its state last changed); also `limited`, `limit_resets` (e.g. `3:45pm`, or `null`), `todo_done` and `todo_total` (the todo list's progress, from `TodoWrite` or from the `TaskCreate`/`TaskUpdate` task list, or `null`), and `context_percent` and `cost_usd` (from `POST /status`, or `null` before the first one) |

New fields may be added; clients should ignore ones they don't know.

## GET /events

[Server-Sent Events](https://html.spec.whatwg.org/multipage/server-sent-events.html): the `/state` JSON, once right away and then again whenever it changes.

```http
GET /events HTTP/1.1
Host: 127.0.0.1:47821

HTTP/1.1 200 OK
Content-Type: text/event-stream
Cache-Control: no-cache
Connection: close

data: {"background":0,"buddy":"Mochi the dumpling","error":false,"project":null,"sessions":[],"subagents":0,"top":"idle","waiting":0}

data: {"background":0,"buddy":"Mochi the dumpling","error":false,"project":"parser","sessions":[…],"subagents":0,"top":"working","waiting":0}

: keepalive

```

- Each message is one `data:` line holding the whole JSON (never split over lines), followed by a blank line. There are no `event:`, `id:` or `retry:` fields.
- **Pushed, not polled.** The app sends a message when the state it shows changes: a session's state, error, subagent count, context or cost, the session list, or the chosen buddy. Changes are debounced by 250 ms, and a state identical to the last one sent isn't sent again (an event that changes nothing visible, like most `PostToolUse`s, sends nothing). The first message on a connection is always sent.
- Every 30 seconds an idle stream gets a comment line (`: keepalive`), which clients must ignore.
- The response has no `Content-Length`: it ends when either side closes the connection. The app closes it when it quits or restarts its server (after **Switch to a Free Port**), so clients should reconnect, with a delay, when the stream ends.
- At most **8** streams are open at once; the next one gets `503 Service Unavailable`.

With curl: `curl -sN http://127.0.0.1:47821/events`.

## Writing another front end

To replace the macOS app on another platform, listen on `127.0.0.1` at the same port (honouring `~/.claude-buddy/port`), accept `POST /event` as above, and answer `GET /health` so `scripts/fake-events.sh` and the troubleshooting steps work. The hook script runs anywhere with bash and curl (it needs `jq` there, as its fallback uses macOS's `plutil`); its `ps` and terminal headers are macOS-flavoured but harmless elsewhere. The state rules in `SessionStore.swift` are covered by `Tests/ClaudeBuddyTests/SessionStoreTests.swift`, which is a good checklist for a port.
