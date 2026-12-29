# Claude Buddy

A small animated character for your macOS desktop that shows what your Claude Code sessions are doing, so you can work on something else and check in only when one needs you.

*Claude Buddy is an unofficial, community project. It is not made by, affiliated with or endorsed by Anthropic; "Claude" and "Claude Code" are Anthropic's trademarks.*

Meet **Mochi**, an apricot dumpling with a sprout on its head. It's drawn entirely in SwiftUI (no image assets) and floats above your windows on every Space.

| State | When | What Mochi does |
|---|---|---|
| Idle | no sessions, or nothing happening | dozes with droopy eyes; a "z" drifts up now and then |
| Working | you sent a prompt | focused look, typing dots |
| Done | Claude finished (`Stop`) | double jump and confetti, then a **Done!** bubble with the project folder. Stays until you click it or send a new prompt |
| Needs you | permission prompt, waiting for input (`PermissionRequest`, `Notification`) | waves, hops, glows; a pulsing red **Need you!** bubble, with the tool it wants (**Need you! · Bash**). The loudest state |
| Error | Claude stopped on an error (`StopFailure`) | like Needs you, with **Oops!** |
| Usage limit | Claude stopped on a usage limit (`StopFailure` with `rate_limit`) | dozes under a quiet **Limit · back at 3:45pm** bubble (no sound, no badge), until the limit lifts and Claude Code continues, or you send a prompt |

With several sessions running, Mochi shows the most urgent one (Needs you > Done > Working > Usage limit > Idle), and a red badge counts the sessions waiting on you. While a session compacts its conversation (`PreCompact`), a quiet **Compacting…** bubble shows, unless something more urgent is up.

**Context and cost.** With the [status line bridge](#the-status-line-bridge) installed, each session's row in the hover list shows how full its context window is and what it has cost so far (*Working · 12m · 62% · $1.40*). Once the session Mochi shows passes 80% of its context, a small gauge appears at Mochi's top left (orange, red from 95%), so you know a compaction is coming; it gives way to *Done!* and *Need you!*. Set a **cost cap** per session under **Settings… ▸ Alerts** (off by default) and a session past it gets an orange row, and Mochi a little gold **$** coin with a frown. Every buddy shows these the same way, pack buddies included.

**Mini clones.** When Claude runs subagents (the Agent tool, often several in parallel), a small copy of your buddy pops out of its side for each one and stands beside it, bobbing away; when a subagent finishes, its mini hops back in. Up to three minis show, plus a **+N** chip for the rest. They count the subagents of every working session, and only appear while the buddy shows Working: *Done!* and *Need you!* always take over (the minis hop back in, and pop out again if work resumes). **Background subagents** are the exception: they keep working after Claude's turn ends, so their minis stay out whatever the buddy shows, swaying slowly under a small spinner instead of bobbing, and hop back in when they finish. The session list says how many are left (*Done · 2 in background*).

### Watching the Mac

The buddy also keeps an eye on the MacBook around your sessions, with a small prop beside it (or a drop on its head) that every buddy shares:

| Condition | When | What you see |
|---|---|---|
| Keeping awake | a session is working, or has background subagents running | a steaming coffee cup. The Mac doesn't go to sleep on its own meanwhile (see below) |
| Low battery | on battery at 15% or less (10, 15, 20 or 25%) while a session works | a battery with a blinking red sliver, and one notification per discharge, *Plug in — 2 sessions running*, if **Notify When It Needs You** is on. Plugging in takes the notification away |
| Offline | no network connection (Wi-Fi off or out of range, cable out) while a session works | a struck-through Wi-Fi sign. A session that fails then says **Oops! · offline** |
| Hot | macOS reports the Mac's thermal state as serious or critical | a sweat drop beside the buddy's eye |
| On a call | another app uses the microphone, or a camera is on | with **Quiet During Calls**, no sounds, and the buddy fades and lets clicks through, as in ghost mode, until a session needs you |

One prop shows at a time: low battery, then offline, then hot, then the coffee cup, the first that applies. Like the mini clones, they make way for *Done!*, *Need you!* and *Oops!*.

- **Keep Awake While Working** (on by default) holds the same power assertion as `caffeinate -i` while any session is working or has background subagents running, and lets go as soon as none is, when you quit, or when a working session hasn't been heard from for 30 minutes (its stop event was probably lost). `pmset -g assertions` lists it under Claude Buddy. It only stops *idle* sleep: the display still sleeps and locks as usual, and choosing Sleep or a nearly empty battery still put the Mac to sleep. **Closing the lid sleeps a MacBook anyway**, on battery or on power, unless it's in clamshell mode (power adapter and an external display connected); no app can change that without `sudo pmset`.
- **Offline** means no network path at all (`NWPathMonitor`). A Wi-Fi network without internet, or a captive portal, still counts as online: the app doesn't send anything to find out. An error up to a minute after the network comes back still counts as offline, since Claude Code retries for a while before it gives up.
- **On a call** is any other app recording from a microphone (Core Audio's per-process input state, so the buddy's own sounds don't count, and neither does music playing through a headset) or any camera running (CoreMediaIO). Siri, Dictation and Voice Control don't count: they switch the microphone on in bursts whenever you talk to the Mac. **Quiet During Calls** (on by default) leaves Mute Sounds and Ghost Mode as you set them. Notifications still appear; macOS hides them itself while you share your screen, if you've set it to.

All of this follows notifications from macOS (power sources, thermal state, network path, Core Audio and CoreMediaIO), so nothing polls. Turn each part on or off under **Mac ▸** in the menu, or in the Settings window's Mac tab.

### Pick your buddy

Right-click the buddy (or open the menu bar icon) and choose **Buddy ▸**. It opens a grid of every buddy, drawn in full colour with its name underneath, and your current one is ringed and ticked. Click a buddy to switch to it. Your choice is remembered, and the menu bar icon changes to match.

![Every buddy in every state: idle, working, done, needs you, error](docs/gallery.png)

**Surprise Me**, below the grid, shows a random buddy instead, a new one each time the app starts; picking a buddy turns it off. You can also give projects buddies of their own in `~/.claude-buddy/buddies.json` (see [Configuration](#configuration)), so you can tell at a glance which project needs you.

| Buddy | Look | Its own touches |
|---|---|---|
| **Mochi** | apricot dumpling with a sprout | sprout droops when asleep |
| **Bolt** | boxy robot with a screen face | antenna light: dim when idle, blinking blue while working, green when done, flashing red when it needs you |
| **Puff** | soft lavender cloud | a sun peeks out when done; a little rain cloud on errors |
| **Prickle** | cactus in a terracotta pot | waves a cactus arm; its bud blooms into a flower when done |
| **Pip** | round lemon chick | pecks while working, flaps its wings when done |
| **Inky** | teal baby octopus | blows bubbles while dozing, ripples its tentacles while working, curls them up when done, puffs ink on errors |
| **Sherlock Holmes** | deerstalker and cape | magnifying glass while working, a clue board and light bulb when done; footprints in a "?" on errors |
| **Swirl** | a flock of indigo dots swirling inside an invisible circle | dots settle to the bottom while dozing, stream round its face while working, gather into a gold ring when done, pulse like a heartbeat when it needs you, jitter and drop out on errors |

All buddies share the same states, bubble, badge, sounds and click behavior.

### Design your own buddy

Every buddy is one Swift file, drawn in code on a shared 160×140 canvas: no image assets, no animation tools. The face, bubbles, badge, sounds and the motion for every state come for free, so a new buddy is mostly its body and a few touches of its own.

1. **Scaffold it.** `scripts/new-buddy.sh Fizz` writes `Sources/ClaudeBuddy/Character/Buddies/FizzBody.swift`, a small working buddy, and adds it to the picker.
2. **Draw it.** Replace the template's body with yours and set where its eyes, mouth and arms go in its `CharacterSpec`. Give each state a touch of its own: something sleepy, something busy, a celebration, and an "oops".
3. **See it.** `scripts/build.sh --run`, pick it under **Buddy ▸**, and run `scripts/fake-events.sh demo` to watch it go through every state. Render the snapshots to check every pose, light and dark.
4. **Share it.** Open a pull request for an original character, or keep it in a [buddy pack](Sources/ClaudeBuddy/Packs/README.md) of your own (`scripts/new-buddy.sh Fizz --pack mine`).

[Adding a buddy](CONTRIBUTING.md#adding-a-buddy) has the details: the canvas, the spec, arms and waving hands, the menu bar icon, and live effects in Core Animation. Swirl (`SwirlBody.swift`) is a good example of a buddy with its own animation; Sherlock (`SherlockBody.swift`) shows the full set of drawing conventions.

**Buddy packs.** More buddies can come from a pack: a folder of buddies kept in its own repository and compiled in when you build from source. Buddies of characters someone else owns (from films, comics, games or TV) belong in a pack, not in this repository. See [Buddy packs](Sources/ClaudeBuddy/Packs/README.md).

## Requirements

- macOS 14 or later (developed on macOS 27)
- Swift via the **Command Line Tools** (`xcode-select --install`); full Xcode isn't needed
- For click-to-focus: **iTerm2** or **Terminal** jump to the session's exact tab; **WezTerm** to its exact pane; **cmux** to its exact panel; Ghostty, VS Code, Cursor, Windsurf, Warp, kitty, Alacritty, Hyper and Zed are brought to the front (without picking the tab). See [Using it](#using-it)
- `jq` for the install scripts, which ships with macOS 15 and later (`brew install jq` otherwise). The hook itself works without it

## Install a prebuilt release

No Swift toolchain needed. Releases are universal: they run on Apple silicon and Intel Macs.

1. Download `ClaudeBuddy-<version>.zip` from the [Releases](../../releases) page and unzip it. You get a `ClaudeBuddy-<version>` folder with the app, the hook and the install scripts.
2. Move the app into place:

   ```sh
   mkdir -p ~/Applications
   mv ~/Downloads/ClaudeBuddy-<version>/ClaudeBuddy.app ~/Applications/
   ```

3. If the release notes say the app is signed with a Developer ID and notarized, just open it. Otherwise it's signed ad hoc, so macOS refuses the first launch ("Apple could not verify…"). Either clear the quarantine flag:

   ```sh
   xattr -dr com.apple.quarantine ~/Applications/ClaudeBuddy.app
   open ~/Applications/ClaudeBuddy.app
   ```

   or right-click the app in Finder, choose **Open**, and confirm (on newer macOS you may have to click **Open Anyway** under System Settings › Privacy & Security instead).
4. Connect Claude Code. On first launch the **Setup & Health** window opens: click **Install Hooks…**, which runs the install script in Terminal, where you see the change and confirm it (see [Setup & Health](#setup--health)). Or run it yourself from the unzipped folder, as described in [Connect Claude Code](#connect-claude-code):

   ```sh
   cd ~/Downloads/ClaudeBuddy-<version>
   scripts/install-hooks.sh
   ```

   It copies the hook to `~/.claude-buddy/`, so you can delete the folder afterwards. The app carries its own copy of the scripts too, in `ClaudeBuddy.app/Contents/Resources/scripts/` (`uninstall-hooks.sh` is there for later).

**With Homebrew:**

```sh
brew tap shivamsingh262/tap
brew trust shivamsingh262/tap   # Homebrew 7 and later only load casks from trusted taps
brew install --cask claude-buddy
xattr -dr com.apple.quarantine /Applications/ClaudeBuddy.app   # not notarized: see step 3 above
```

Then open the app and use **Setup & Health…** to connect Claude Code. How the cask is kept up to date is in [packaging/homebrew](packaging/homebrew/README.md).

## Build and run

```sh
scripts/build.sh --install   # build, copy to ~/Applications/ClaudeBuddy.app and launch
scripts/build.sh --run       # or: build and launch from build/ (for development)
scripts/build.sh             # or: just build build/ClaudeBuddy.app
UNIVERSAL=1 scripts/build.sh # or: build for Apple silicon and Intel (as releases are)
scripts/test.sh              # run the tests (session rules, HTTP parsing and routing, terminal header checks, placement, install-hooks.sh, the hook's output, buddy-run)
```

Mochi appears in the bottom-right corner, and a small Mochi icon appears in the menu bar. Claude Buddy has no Dock icon and never takes focus.

> **Why the build script is unusual.** With only the Command Line Tools installed, the macOS 27 SDK declares SwiftUI's `@State` as a compiler macro whose plugin ships only with Xcode, and SwiftPM's new default build backend fails to start. `build.sh` therefore builds against the newest installed macOS 26 SDK using `--build-system native`. The app runs fine on macOS 27. With full Xcode you can override this with `SDKROOT=$(xcrun --show-sdk-path) scripts/build.sh`.

## Connect Claude Code

```sh
scripts/install-hooks.sh --dry-run   # see exactly what would change
scripts/install-hooks.sh             # show the diff, ask, back up, apply
```

The install script:

- copies the hook script to `~/.claude-buddy/claude-buddy-hook.sh`;
- **adds** one hook entry per event to `~/.claude/settings.json`: `SessionStart`, `UserPromptSubmit`, `PreToolUse`, `PermissionRequest`, `PostToolUse`, `PostToolUseFailure`, `Notification`, `SubagentStart`, `SubagentStop`, `PreCompact`, `PostCompact`, `Stop`, `StopFailure`, `Interrupt`, `TaskCreated`, `TaskCompleted`, `SessionEnd`. Your existing settings and hooks are kept, and running it twice changes nothing;
- saves a timestamped backup (`settings.json.claude-buddy-backup-YYYYMMDD-HHMMSS`) and shows you the diff before writing anything;
- keeps your file's formatting (key order, `"key" : value` style, escaped slashes, final newline), so the diff shows only the added lines;
- points `statusLine` at the [status line bridge](#the-status-line-bridge), `~/.claude-buddy/claude-buddy-statusline.sh`, which keeps your own status line exactly as it was. Leave it out with `--no-status-line`.

New Claude Code sessions report to the buddy right away; restart sessions that were already running.

**Updating from an earlier version?** Run `scripts/install-hooks.sh` again to copy the new hook script (which reports Terminal, WezTerm, cmux panels and other terminals, not just iTerm2, and the git branch) and add the new events (`SubagentStart` and `SubagentStop` for the mini clones, `PostToolUseFailure`, `PreCompact` and `PostCompact`, and `PreToolUse` for long-running tools; `Interrupt` for Esc and denied prompts, and `TaskCreated` and `TaskCompleted` for task progress, which need Claude Code 2.1.335 or later to fire). The new hook also reports usage limits and todo progress, and the status line bridge the account's usage windows. It adds only what's missing.

### Approve permission prompts from the buddy (opt-in)

Off by default, and the only part of Claude Buddy that answers Claude Code instead of just watching it. When Claude Code asks permission, a card appears above the buddy with what it wants to do (the command, path, URL or search) and **Allow Once**, **Deny** and **Ask in Terminal** buttons. Claude Code's own prompt in the terminal stays open the whole time and works as always: answer there and the card goes away, answer on the card and Claude Code carries on without the prompt.

```sh
scripts/install-hooks.sh --with-approvals   # adds a second PermissionRequest hook; shows the diff first
```

Then turn on **Settings… ▸ Advanced ▸ Approve From the Buddy** (the Setup & Health window says which half is missing). Details:

- Nothing is allowed without your click. There are no rules, no "always allow" and no timeouts that approve: whenever the buddy has no answer (the app isn't running, the setting is off, the buddy is hidden or you chose **Ask in Terminal**, more than 8 prompts are waiting, or two minutes pass), Claude Code's own prompt decides, exactly as without the hook.
- **Allow Once** is disabled for the first moment after a card appears, so a click aimed at something else can't approve it, and for a call too long to review on the card (the text is cut at 400 characters): decide those in the terminal. **Deny** tells Claude "You denied this in Claude Buddy." and lets it carry on.
- The card's text is *one line* worked out by the hook from the tool's input: the `command`, `file_path`, `path`, `url`, `pattern` or `query`, with line breaks shown as ⏎ so a second command on the next line is visible. The rest of the tool input (file contents, edits, plans) never leaves the hook. It's sent to the app on 127.0.0.1 only, kept in memory while the card is up, and is not saved or shown by `GET /state`.
- It's a synchronous hook (the normal hook stays fire-and-forget): `claude-buddy-approve.sh` waits for your answer, up to 140 seconds, with a 150 second timeout in `settings.json`. A hook left waiting after you answered in the terminal is released by the next event of that session.
- A card goes away when its session moves on: the tool ran or failed, you interrupted, the turn ended, or you sent a new prompt. With several tool calls in flight (subagents), a card can go away early; the terminal prompt is still there.
- Needs Claude Code with the `PermissionRequest` hook (the one that already makes the buddy say "Needs you").

**Trying it without touching your settings:** `scripts/dev-claude.sh` starts `claude` with the hooks loaded for that one session only, via `--settings`.

### Setup & Health

The first time the app starts, and whenever you choose **Setup & Health…** in the menu, a small window checks:

- that the hook script is in `~/.claude-buddy/` (and is the one this version of the app ships);
- that `~/.claude/settings.json` runs it for every event the app needs (the list in `hooks/events.txt`, bundled into the app). It only reads the file;
- whether the status line runs the bridge. It's optional, so it's never shown as a problem: without it there's just no context or cost;
- whether the opt-in approval hook is installed, and the setting on (a warning only if you turned it on without the hook);
- that the server answers on `127.0.0.1` at the configured port;
- whether macOS lets Claude Buddy control iTerm2, Terminal and (if it's installed) cmux for click-to-focus, asked without triggering the permission prompt. That works only while the terminal is running; **Test** sends it a harmless script, so macOS asks now rather than on your first click.

**Install Hooks…** opens Terminal and runs the install script bundled in the app, so you see the diff and confirm it there. The app never changes `settings.json` itself.

### How the hook works

`hooks/claude-buddy-hook.sh` reads the hook JSON from stdin and keeps only `hook_event_name`, `session_id`, `cwd`, `notification_type`, `message`, `tool_name`, `agent_id`, `agent_type`, `source` and `tool_use_id` (plus `error` on `StopFailure`: the error type, like `rate_limit`, and `task_id` on `TaskCreated` and `TaskCompleted`, never the task's subject or description), so prompts, tool inputs and tool output never leave the hook. A few things it works out itself and sends as short values: on a usage limit, the reset time from the error (`limit_resets`, e.g. `3:45pm`, matched to that exact shape, with the rest of the message left behind), and on `PostToolUse` for `TodoWrite`, how many todos are completed and how many there are (`todo_done`, `todo_total`; the todos' text never leaves the hook). It adds `git_branch`, the branch checked out in `cwd`, read from the nearest `.git/HEAD` without running `git` (in a worktree, `.git` is a file pointing at the real one); a detached HEAD sends none. It uses `jq` when installed, and otherwise reads each field with `/usr/bin/plutil` and builds the JSON itself; if neither can read the payload, it sends nothing. (Without `jq`, counting todos takes one `plutil` per todo, so a list of over 50 sends no counts.) It adds which terminal the session runs in as headers (`X-ITerm-Session-Id`, `X-Term-Program`, `X-Terminal-Bundle-Id`, `X-TTY`, `X-WezTerm-Pane`, `X-Cmux-Surface-Id`, from `ITERM_SESSION_ID`, `TERM_PROGRAM`, `__CFBundleIdentifier`, the tty of the `claude` process, `WEZTERM_PANE` and `CMUX_SURFACE_ID`) and POSTs to `http://127.0.0.1:47821/event` **in the background**. The tty is found by walking up from the hook to the nearest parent process with a terminal (the hook itself runs without one); that, too, happens in the background. It always exits 0 with no output, in about 10 ms, even when the app isn't running, so it can't slow down or break Claude Code.

### The status line bridge

Claude Code runs one [status line](https://code.claude.com/docs/en/statusline) command after each message, and gives it the session's context window use and cost ([what's in that input](https://shivamsingh262.com/notes/claude-code-status-line/#what-claude-code-gives-a-status-line), field by field). `hooks/claude-buddy-statusline.sh` (copied to `~/.claude-buddy/`) sits in that place:

- **Your status line stays as it is.** The install saves your `statusLine` command, byte for byte, in `~/.claude-buddy/statusline-chain` and changes only the `command` in `settings.json` (`padding` and the rest stay). The bridge runs your command with `/bin/sh` on the same input, so its output, and its exit status, are exactly your command's. Uninstalling puts your command back.
- **With no status line of your own**, it prints a short one: *62% context · $1.40*. (Claude Code hides some keyboard hints in its footer once there's any status line; install with `--no-status-line` to keep things as they were, without context and cost.)
- **In the background** it POSTs the session id, the percentage, the cost and (on Pro and Max plans) the share used of your 5-hour and weekly usage windows with their reset times, numbers only, to `http://127.0.0.1:47821/status`, and only when they changed since the last time the app took them (it remembers that in your temp folder). It reads them with `jq`, or `/usr/bin/plutil` without it, prints nothing else, and never fails because the app isn't running. With a status line of your own, it reads them in the background too, so your command starts right away.

The percentage is Claude Code's `context_window.used_percentage` and the cost its `cost.total_cost_usd`, an estimate at list price that may differ from your bill. A project's own `statusLine` (in its `.claude/settings.json`) replaces yours and the bridge's there, so those sessions show neither.

**Usage windows.** On Pro and Max plans the status line input also carries `rate_limits`: how much of your 5-hour and weekly usage is spent, and when each resets (see [what's in that input](https://shivamsingh262.com/notes/claude-code-status-line/#what-claude-code-gives-a-status-line)). Unlike context and cost they belong to your account, not a session, so the app keeps the newest report of each. The session list's header shows them (*5h 72% · 7d 31%*, orange from 80%, red from 95%; with little room the weekly share goes first, and hovering names both with their reset times), and so does a *Usage* line in the menu. The first time a window passes 90% the buddy says so in a bubble (*5-hour limit: 91% used · Resets 3:45pm*), and posts a notification when **Notify When It Needs You** is on, with no sound, once per window and period: before Claude Code stops, where the *Limit · back at 3:45pm* bubble only comes after. A window that has reset counts as unknown until the next report. With no usage windows in the input (an API plan, or before a session's first reply) none of this shows.

`PostToolUse` is there so that when you approve a permission prompt in the terminal, Mochi goes back to *working*. Without it, Mochi would keep saying *Need you!* until Claude finished. `PostToolUseFailure` does the same when the approved tool fails (a command exiting with an error). Only the tool that asked counts, from the agent that asked, so a parallel tool or a subagent's tool finishing first doesn't calm Mochi down. Denying a prompt sends neither: a plain denial ends the turn without `Stop`. Claude Code reports that with `Interrupt` (version 2.1.335 or later), so Mochi calms down at once; with an older one, when you send your next prompt, when you click it, or when Claude Code reports it's idle at its prompt (`idle_prompt`).

`Interrupt` fires whenever something cuts the main conversation's turn short: Esc, Ctrl-C, a denied permission prompt or a rewind. `Stop` doesn't fire for any of them, so before it Mochi kept saying *Working* until your next prompt. Now a working session (or one at a prompt) goes idle, quietly: not *Done!*, since nothing finished. The turn's own subagents go with it; background ones carry on. A session that is done, resting on a usage limit or showing an error is left as it is.

`SubagentStart` and `SubagentStop` carry the subagent's `agent_id` (and `agent_type`, e.g. `Explore`), which drive the mini clones. The app keeps the running ones per session as a set of ids, so a repeated start, or a stop for one of Claude Code's internal agents, can't throw the count off. A stop that arrives under another session id (a conversation restarted mid-turn carries on under a new one) is matched to the session that started the subagent, since agent ids are unique. A subagent's hooks report its own folder, often a worktree, so they never rename the session the buddy shows. A turn waits for its foreground subagents, so the ones still running at `Stop` are background ones: they're kept, marked as such, until their own `SubagentStop`. Everything is cleared when the turn fails (`StopFailure`), the session ends (`SessionEnd`) or is resumed or cleared, and one with no hook activity for 30 minutes is dropped, so a lost stop event can't leave a mini behind. Background subagents return from the Agent tool right away, which is why the count comes from these events rather than `PostToolUse`.

`PreToolUse` times tool calls: each one runs from its `PreToolUse` to the `PostToolUse` (or `PostToolUseFailure`) with the same `tool_use_id`, so parallel calls and subagents' tools are told apart. Once the main agent's tool has run for 30 seconds, the session list says so (*Running Bash · 6m*), with an hourglass after 5 minutes. The time includes a permission prompt's wait, since there's no event for the moment you approve. Running tools are forgotten when the turn ends, fails or is denied. `PreToolUse` runs for every tool call (in the background, like every other event); it never changes what the buddy shows, so the *Need you!* and approval rules above work whichever of it and `PermissionRequest` arrives first.

A **usage limit** ends the turn with `StopFailure` and `error` `rate_limit`. Rather than *Oops!*, the session rests: it counts as idle, outranking only other idle sessions, makes no sound and adds nothing to the badge, and Mochi dozes under *Limit · back at 3:45pm* (just *Usage limit* when the error names no reset time). Tool and subagent events that straggle in from before the limit don't wake it. It lifts when Claude Code continues by itself after the reset (the `quota_auto_resume_fired` notification: back to working), when you send a prompt, or when another notification needs you (`quota_auto_resume_stale`: press Enter to continue). Failing that, it lifts at the reset time, and the session is kept past the usual 3 hours until then. Other rate limits (a server-side 429 has the same `rate_limit` type) show the same way, without a time.

**Todo and task progress:** when Claude keeps a todo list with `TodoWrite`, the session list shows how far it's got (*3/7*, with a small bar while it works). Newer models track their plan with `TaskCreate`/`TaskUpdate` instead; those show the same way, counted from the `TaskCreated` and `TaskCompleted` events, which carry only the task's id (the hook sends nothing else about it). The list counts every task the app has seen made, by anyone: subagents and teammates share it. A task finished before the app saw it made still counts, so a session the app joined midway can show a short list. A list that's all done goes away with the next turn; `/clear` and resume clear it. Tasks deleted with `TaskUpdate` have no event, so they keep the list from ever looking done until `/clear`. A session with no list at all shows nothing.

## Using it

- **Click the bubble or Mochi** to jump to that session's terminal, and mark it seen. How close it gets depends on the terminal:

  | Terminal | Click goes to | How |
  |---|---|---|
  | iTerm2 | the exact window, tab and split pane | AppleScript, by `ITERM_SESSION_ID` |
  | Terminal | the exact window and tab | AppleScript, by the tab's tty |
  | WezTerm | the exact tab and pane | `wezterm cli activate-pane`, by `WEZTERM_PANE` |
  | cmux | the exact window, workspace and panel | AppleScript, by `CMUX_SURFACE_ID` |
  | Ghostty, VS Code, Cursor, Windsurf, VSCodium, Warp, kitty, Alacritty, Hyper, Zed | the app (its frontmost window) | brought to the front; there's no reliable way to pick the tab |
  | inside tmux | the terminal app (iTerm2: the tab tmux was started from) | tmux's panes aren't the terminal's tabs |

  The first time, macOS asks whether Claude Buddy may control iTerm2, Terminal or cmux: click **Allow**. If the tab has been closed, Mochi says so and calms down anyway. A terminal that isn't running is never launched.
- **Hover over Mochi** to see the list of sessions: project and git branch, state, and how long ago it changed. A session waiting on you shows what for (Claude's message, or the tool), a working one how long its turn has run, with an hourglass after 10 minutes, or the tool that has been running for over 30 seconds (*Running Bash · 6m*). A todo list's progress shows beside it (*3/7*), and a session on a usage limit when it resets (*Limit · back at 3:45pm*). Sessions that would look the same are told apart by their parent folder, or numbered. Click a row to jump to that session.
- **Snooze** a session for 30 minutes with the moon button on its row (or right-click the row, or **Snooze for 30 Minutes ▸** in the menu). Until it runs out or you unsnooze it, that session doesn't drive Mochi, the badge or the sounds; it stays in the list, dimmed, with the time left.
- **Press ⌃⌥B** from any app to jump to the most urgent session, just like clicking Mochi. Pick another shortcut, or turn it off, under **Jump Hotkey**. It needs no Accessibility permission; if another app already uses the shortcut, Mochi says so.
- **Right-click** Mochi, or use the **menu bar icon** (which shows the waiting count), for: sessions, Mark All as Seen, Snooze, Hide/Show Buddy, Mute Sounds, Alerts, Mac (keep awake, low battery, quiet during calls), Buddy, Size (Small/Medium/Large: 100/120/140 px), Position, Ghost Mode, Jump Hotkey, Launch at Login, Settings, Setup & Health, Check for Updates, and Quit.
- **Settings…** (⌘, while the menu is open) gathers all of these in one window, in five tabs: General (buddy, Surprise Me, size, Launch at Login, automatic update checks), Position (corner, Follow the Active Screen, Hide in Full Screen, Ghost Mode, the hotkey), Alerts (sounds, with a button to hear each, notifications, reminders, the cost cap), Mac (Keep Awake While Working, the low-battery warning and its level, Quiet During Calls) and Advanced (the port, `buddies.json`, Setup & Health). It and the menu change the same settings, so they always agree.
- **Updates:** **Check for Updates…** asks GitHub for the latest release; **Check for Updates Automatically** (off by default) does it at launch and once a day. When there's a newer version, the menu shows **Update available: v…** at the top, which opens its release page; the app doesn't download or install anything. Builds made without a GitHub `origin` remote have no update check.
- **Drag** Mochi anywhere; its position is remembered. Or pin it to a corner of the main screen under **Position** (dragging it puts it back to Stay Where I Put It). With **Follow the Active Screen**, it moves to the same corner of whichever screen you switch to (the frontmost app's window, or the pointer). If its display is unplugged, Mochi moves onto one that's left, and goes back when the display does.
- **Hide in Full Screen** (under Position) tucks Mochi away while a full-screen app, or a slideshow, covers its screen. Screen sharing itself can't be detected with public APIs, so Mochi stays put during a share that isn't full screen. A call can be (the microphone or camera in use): with **Quiet During Calls** (under **Mac ▸**, on by default) Mochi fades and goes silent until a session needs you (see [Watching the Mac](#watching-the-mac)).
- **Ghost Mode** fades Mochi (to 25, 50 or 75%) while nothing needs you, and lets clicks go through it to whatever is underneath. It comes back, clickable, as soon as a session is done or needs you. While it's a ghost, hovering doesn't show the session list and right-clicking doesn't open the menu: use the menu bar icon or the hotkey.
- **Sounds:** "Glass" when a session is done, "Ping" when one needs you (or hits an error). Pick another system sound, or None, for each under **Alerts ▸**; Mute Sounds turns them all off.
- **Notifications** (off by default): **Alerts ▸ Notify When It Needs You** posts a macOS notification for *Need you!* and *Oops!*, and **Notify When Done** for *Done!*. macOS asks for permission the first time you turn one on. Click a notification to jump to that session, like clicking the bubble; it's taken out of Notification Center once the session is seen.
- **Reminders:** a *Need you!* nobody answers plays its sound (and notification) again after 5 minutes, then every 10 minutes, three times at most. Turn this off with **Remind If Not Answered**.
- **Quiet When Its Terminal Is in Front** skips the sound and notification for a session whose terminal is already the frontmost app, since you're probably looking at it.
- **Focus / Do Not Disturb:** notifications follow your Focus like any app's. The sounds don't: macOS has no public way for an app like this to read the Focus state (`INFocusStatusCenter` needs an entitlement an ad hoc signed app can't have). If you want Focus to silence the buddy, turn on notifications and pick None for the sounds.
- A resumed session (`SessionStart` with `source` `resume`) starts calm: a *Done!* or *Need you!* left from before is cleared.
- Sessions are forgotten on `SessionEnd` or after 3 hours with no events. They're saved to `~/.claude-buddy/sessions.json` (a second after each change, and on quit), so relaunching the app picks up where it left off (snoozes included); sessions and subagents that went quiet for too long while it wasn't running are dropped at launch.

Turn on **Launch at Login** from the installed copy in `~/Applications`, so the login item points at a copy that doesn't move.

### Watch any command: buddy-run

`buddy-run` shows any command on the buddy as a **job**, next to your Claude Code sessions, so a long build or test run can tell you when it's done too:

```sh
buddy-run make test
buddy-run --name deploy ./scripts/deploy.sh staging
```

The job shows as *Working* while the command runs, *Done!* when it exits 0, and *Oops!* when it fails; the list says **Failed · exit 2**. Clicking it jumps back to the terminal tab it runs in, like a session, and a job you've seen done or failed leaves the list. In the list a job has a small **job** tag and is named after its command and folder (**make test · api-server**).

- **Only what runs a while.** A command that finishes within 3 seconds isn't shown at all (set `BUDDY_RUN_MIN_SECONDS`; 0 shows everything), and neither is one you stop yourself with ctrl-C (or a signal sent to buddy-run): you're right there.
- **Transparent.** The command gets the same stdin, stdout and stderr, and buddy-run exits with its status (or dies of the same signal), prints nothing of its own, and works the same when the app isn't running. Signals from the terminal (ctrl-C, ctrl-\, ctrl-Z, closing the tab) reach the command directly; TERM and HUP sent to buddy-run are passed on. It runs a program, not a shell alias or function (use `buddy-run sh -c '…'` for those).
- **Arguments stay in the terminal.** The job is named after the program, plus the first argument only when it's a plain lowercase word, like a subcommand (`make test`, `npm run`, `cargo build`). Other arguments are never sent, since they may hold secrets; `--name` names the job yourself.
- **Never stuck.** A job whose buddy-run was killed outright (no end, and no 5-minute heartbeat) is dropped after 15 minutes.

`scripts/install-hooks.sh` copies it to `~/.claude-buddy/buddy-run`, next to the hook script it sends its events through (so they carry the terminal and git branch like a session's). Add an alias to your shell's startup file:

```sh
alias buddy-run=~/.claude-buddy/buddy-run
```

or link it into a folder on your `PATH` (`ln -s ~/.claude-buddy/buddy-run ~/bin/`). It's also in the app, at `ClaudeBuddy.app/Contents/Resources/scripts/buddy-run`, and in a checkout at `scripts/buddy-run`. How jobs travel over the protocol is in [docs/PROTOCOL.md](docs/PROTOCOL.md#jobs).

### CI status for session branches

Sessions already know their git branch. With **Settings… ▸ Advanced ▸ Show CI Status for Session Branches** (off by default), the session list also shows how that branch's latest GitHub Actions run went: a red **✕ CI** when it failed, a green **✓ CI** when it passed, a blue one while it runs. Click it to open the run on GitHub. It uses the [GitHub CLI](https://cli.github.com), which must be installed (Homebrew or MacPorts) and logged in (`gh auth login`); Settings says if it isn't. A folder that isn't a GitHub repository, or a branch with no runs, shows nothing.

Each branch is checked when its session first shows up, then every 5 minutes (or 2 or 10, under **Check Every**), one at a time, and not at all while there are no sessions. See [Privacy and security](#privacy-and-security) for exactly what that sends.

## Testing without Claude Code

```sh
scripts/fake-events.sh demo        # one session through every state (~40 s)
scripts/fake-events.sh multi       # three sessions: priority + badge
scripts/fake-events.sh branches    # three sessions in one repository and its worktree: names told apart
scripts/fake-events.sh parallel    # four subagents start, then finish one by one (mini clones)
scripts/fake-events.sh background  # two subagents outlive the turn ("Done!"), then finish
scripts/fake-events.sh limit       # a usage limit ("Limit · back at …"), then it lifts by itself
scripts/fake-events.sh long-tool   # a Bash call running for 40 s ("Running Bash · <1m" in the list)
scripts/fake-events.sh todos       # a todo list ticked off one by one ("3/5" in the list)
scripts/fake-events.sh tasks       # a task list (TaskCreate/TaskUpdate) ticked off one by one
scripts/fake-events.sh ask-approval # a permission prompt with Allow/Deny on the buddy (needs the setting on);
                                   #   [project-name] [command]; waits for your click
scripts/fake-events.sh interrupts  # Esc mid-turn, then a denied prompt: calm at once, not "Done!"
scripts/fake-events.sh limits      # the account's 5-hour and weekly usage climbing past 80, 90 and 95%
scripts/fake-events.sh usage       # context filling up, cost rising: the gauge, then the "$" coin
scripts/fake-events.sh context     # one status line refresh: [project-name] [percent] [cost]
                                   #   [5h percent] [7d percent]
scripts/fake-events.sh agent-start # one subagent starts / stops: agent-start, agent-stop
                                   #   [project-name] [agent-id]
scripts/fake-events.sh attention   # single events: start, working, attention, approve, fail,
scripts/fake-events.sh finished    #   finished, waiting, error, compact, compacted, resume, end,
                                   #   limited, unlimited, tool-start, tool-end, interrupt,
                                   #   task-create, task-done
                                   #   [project-name]
scripts/fake-events.sh job         # a buddy-run job that runs ~8 s, then fails (exit 2)
scripts/fake-events.sh status      # what the app is tracking (GET /sessions)
scripts/fake-events.sh clear       # end all fake sessions
```

Fake events go through the real hook script (and status line refreshes through the real bridge, without running your own status line), and they carry the terminal and tab you run them in, so clicking the bubble jumps back to that tab. The "$" coin shows once you turn on the cost cap (Settings… ▸ Alerts) at $5 or less.

`build/ClaudeBuddy.app/Contents/MacOS/ClaudeBuddy --snapshot <dir>` renders every buddy in every state, the mini clones, the session list, the menu bar icons, the Settings window and the Mac condition props to PNGs without opening a window, and `scripts/gallery.sh` redraws the gallery above (`docs/gallery.png`).

## Configuration

- **Port:** 47821 by default. To change it, type a number (1024–65535) under **Settings… ▸ Advanced** and click **Apply**: it's saved to `~/.claude-buddy/port` and the server restarts there. Or put the number in that file yourself and relaunch the app. The hook reads the same file on every run. If the port is taken, the menu shows a ⚠︎ line and **Switch to a Free Port**, which does this for you and restarts the server without relaunching.
- **A buddy per project:** `~/.claude-buddy/buddies.json` maps projects to buddy ids, and the buddy (and the menu bar icon) switches to the top session's one:

  ```json
  {
    "my-repo": "bolt",
    "/Users/me/work": "puff",
    "~/scratch": "pip"
  }
  ```

  **Settings… ▸ Advanced** shows the file in Finder, or writes a small example to start from. A key starting with `/` or `~/` matches every project in that folder; any other key matches a project folder by name. A name beats a folder, and a deeper folder beats a shallower one. Projects with no match show the buddy you picked (or Surprise Me's). The ids are `mochi`, `bolt`, `puff`, `prickle`, `pip`, `inky`, `sherlock` and `swirl`, plus those of any installed buddy packs. Changes to the file apply with the next hook event, without relaunching.
- **Everything else** (size, sounds, alerts, visibility, position, ghost mode, the hotkey) is in the menu and the Settings window, and saved in the app's preferences (`defaults read dev.shivam.ClaudeBuddy`).

## Integrations

Other tools can show what the buddy shows. `GET /state` returns it as one line of JSON (the top state, the waiting count, running subagents, the buddy, and each session with its context and cost), and `GET /events` streams the same JSON as Server-Sent Events whenever it changes, so nothing has to poll:

```sh
curl -s 127.0.0.1:47821/state | jq .
curl -sN 127.0.0.1:47821/events
```

[`examples/`](examples) has small ready-to-use scripts (they need `curl` and `jq`):

- `tmux/claude-buddy-status.sh`: a tmux status-line segment, e.g. *Claude: needs you in parser (2)*;
- `sketchybar/claude-buddy.sh`: a SketchyBar item, updated live from `/events`;
- `swiftbar/claude-buddy.10s.sh`: a SwiftBar or xbar menu with every session.

The protocol (the hook's `POST /event` and these endpoints) is described in [docs/PROTOCOL.md](docs/PROTOCOL.md), enough to write a client, or a buddy for another platform that the same hook can talk to.

## Privacy and security

- The server listens on **127.0.0.1 only**. The app makes no network connections of its own, with one exception you control: the update check (and, through `gh`, CI status, below). Only when you choose **Check for Updates…**, or turn on **Check for Updates Automatically** (off by default; then at launch and once a day), it sends one HTTPS GET to `api.github.com/repos/<owner>/<repo>/releases/latest` and reads the latest tag and its page. It sends nothing about you or your sessions beyond what any HTTPS request carries (your IP address, and a `User-Agent` with the app's name and the system's CFNetwork and Darwin versions), and keeps the answer only in memory. Setup & Health asks the app's own server on 127.0.0.1 whether it's up, and reads `~/.claude/settings.json` without ever writing it.
- **CI status** (off by default) makes no connection of its own either: only while it's turned on and there are sessions, every few minutes, it runs `gh run list --branch <branch> --limit 1 --json status,conclusion,url,workflowName` in each session's folder, using the `gh` installed in `/opt/homebrew/bin`, `/usr/local/bin` or `/opt/local/bin`. `gh` then asks `api.github.com`, with your own GitHub login, for the latest workflow run of that branch in the repository the folder's git remotes point to; that request carries the repository and branch names. The app reads the run's status, conclusion, workflow name and page URL from what `gh` prints, keeps them only in memory, and opens the page only when you click it, and only if it's an `https://github.com/` address. `gh` is stopped after 20 seconds.
- `buddy-run` sends only what the hook sends for a session (the folder, git branch and terminal) plus the job's name (the program and maybe a subcommand, never its other arguments) and exit code, to the app on 127.0.0.1.
- Requests that look like they come from a web page (an `Origin` header, or a non-JSON content type) are refused, as are bodies over 256 KB. So web pages can't read the state either.
- Watching the Mac needs no permission and no network: it reads the battery, the thermal state and the network path from macOS, and asks Core Audio and CoreMediaIO only *whether* a microphone or camera is in use, never recording or opening one, so macOS asks for no microphone or camera access. It holds one power assertion while sessions work, and that's all it changes.
- The status line bridge sends the app numbers per session: its id, the share of the context window in use, the cost so far and, on plans that have them, the share used of the 5-hour and weekly usage windows with their reset times (epoch seconds). Nothing else from the status line's input (the model, your folders, the transcript path) leaves it.
- **Approve from the buddy** (off by default, see [above](#approve-permission-prompts-from-the-buddy-opt-in)) is the one place something leaves the hook beyond the fields above: while it's installed *and* turned on, `claude-buddy-approve.sh` sends the app, on 127.0.0.1 only, the session id, the tool name and one line of at most 400 characters saying what the call does (the command, path, URL or search; never file contents or edits). It's kept in memory until the card is gone, never written to disk, and never in `GET /state`. The only way to answer is the buttons on the card: the HTTP protocol lets hooks *ask*, but has no way to decide, so nothing else on your Mac can approve a prompt through the app. Turning the setting off sends every request straight back to the terminal.
- Endpoints: `POST /event`, `POST /status`, `POST /approve` and the read-only `GET /health`, `GET /sessions`, `GET /state` and `GET /events` (see [docs/PROTOCOL.md](docs/PROTOCOL.md)). `/events` takes at most 8 clients at a time.
- The only thing the app controls is your terminal, and only when you click: iTerm2, Terminal and cmux through AppleScript, WezTerm through its own `wezterm cli`, other terminals by bringing the app forward. Every value the hook sends is checked against what those IDs look like before it's used.

## Uninstall

```sh
scripts/uninstall-hooks.sh --dry-run   # see what would be removed
scripts/uninstall-hooks.sh             # show the diff, ask, back up, remove
```

This removes only hook entries that run `claude-buddy-hook.sh` or `claude-buddy-approve.sh` (and any event list left empty by that), puts your own `statusLine` command back (or removes the `statusLine` the install added, if you had none), then deletes `~/.claude-buddy/claude-buddy-hook.sh`, the approval hook, the bridge and `statusline-chain`. Everything else in your settings stays byte-for-byte the same.

To remove the app too:

1. Turn off **Launch at Login** in the menu, then **Quit**.
2. `rm -rf ~/Applications/ClaudeBuddy.app`
3. Optionally: `defaults delete dev.shivam.ClaudeBuddy` and `rm -rf ~/.claude-buddy`

## Troubleshooting

- **Mochi doesn't react.** Open **Setup & Health…** in the menu: it shows what's missing. Or run `curl 127.0.0.1:47821/health`; it should print `ok`. If the menu shows a ⚠︎ line, something else is using the port: click **Switch to a Free Port** below it (see Configuration). For a session started before installing the hooks, restart it.
- **Clicking doesn't switch tabs.** Allow Claude Buddy under System Settings › Privacy & Security › Automation › iTerm2 (or Terminal, or cmux). The build is signed ad hoc, so macOS may ask again after each rebuild. An older hook doesn't report cmux panels, or anything but iTerm2 tabs if it's older still: run `scripts/install-hooks.sh` again to copy the new one (running sessions pick it up with their next event).
- **No notifications.** Check System Settings › Notifications › Claude Buddy, and that a Focus isn't holding them back. If you said no to the first prompt, the buddy turns the setting back off and says so; allow it there and turn it on again.
- **Can't see the menu bar icon.** The menu bar is hidden while an app is full screen, and on notched MacBooks extra icons can be hidden behind the notch.
- **The session says "No terminal to switch to" or "Unknown terminal".** The hook couldn't tell which terminal the session runs in (for example, an older hook from before Terminal support, or a terminal not in the table above).

## Project layout

```
Sources/ClaudeBuddy/
  App/        main.swift, AppDelegate (wiring), MenuController (menu bar + right-click menu),
              BuddyIcons (menu bar silhouettes), AlertsMenu (Alerts ▸), MacMenu (Mac ▸)
  Window/     BuddyPanel (floating panel), BuddyContentView (layers), BuddyMotion / BuddyEffects
              (Core Animation loops), MiniClones (one mini per subagent), BuddyScene (SwiftUI pieces),
              SessionList (hover list), Placement (corners, screens), SetupWindow (Setup & Health),
              SettingsWindow (Settings…), MacSettingsView (its Mac tab), ApprovalCard (Allow/Deny card), ConditionProps (coffee cup,
              battery, no signal, sweat drop), SignalViews (usage limit bubble, todo progress),
              SessionTags (the "job" tag, the CI badge and its settings)
  Character/  BuddyCharacter (buddy list, CharacterSpec, shared face and arms), BuddyView,
              Buddies/ (one file per buddy: palette, spec, shapes, body and menu bar icon),
              MochiParts (shared shapes, eyes, mouth, canvas helpers), MochiEffects (confetti),
              SpeechBubble
  Model/      SessionStore (per-session state machine), HookEvent, SessionUsage (context and cost), Settings,
              BuddyMap (buddies.json), NoticeCenter, MacConditionRules (keep awake, battery, which prop shows),
              SessionSignals (usage limits, running tools, todo and task progress, interrupts), Jobs (buddy-run's jobs),
              RateLimits (the account's 5-hour and weekly usage windows, and the 90% warning),
              Approvals (the opt-in permission cards: request, pending list, settling rules)
  Server/     HookServer (local HTTP on Network.framework)
  System/     TerminalFocus (which terminal, Terminal.app, cmux and WezTerm focus), ITermFocus (AppleScript),
              HotKey (the jump shortcut), WindowList (other apps' windows), LoginItem, Sounds,
              Alerts (sounds, notifications and reminders per session), Notifications,
              UpdateChecker (opt-in release check), HealthCheck (Setup & Health checks),
              MacConditions (watching the Mac), PowerMonitor (keep awake, battery), NetworkMonitor, CallMonitor,
              CIStatus (opt-in CI status of session branches, through gh)
  Debug/      Snapshot (--snapshot, --gallery), AppIcon (--icon)
hooks/        claude-buddy-hook.sh, claude-buddy-statusline.sh (status line bridge), claude-buddy-approve.sh
              (opt-in approvals), events.txt
examples/     tmux, SketchyBar and SwiftBar/xbar scripts using GET /state and GET /events
docs/         PROTOCOL.md (the HTTP protocol)
scripts/      build, test, install-hooks, uninstall-hooks, fake-events, dev-claude, package-release (release zip,
              signing and notarization), new-buddy (scaffold a buddy), gallery (docs/gallery.png),
              icon (Resources/AppIcon.icns),
              buddy-run (show any command as a job)
packaging/    homebrew (cask template)
Tests/        ClaudeBuddyTests (Swift Testing), install-hooks (script tests on sample settings files),
              hook (what the hook sends for sample payloads, with and without jq),
              statusline (what the bridge sends), approve (what the approval hook sends and prints),
              buddy-run (exit status, pipes, signals and events, with the app absent)
.github/      CI (build, tests, shellcheck, snapshot PNGs as an artifact) and tag-triggered releases
```

To build, test and add buddies, see [CONTRIBUTING.md](CONTRIBUTING.md).

**Low CPU by design:** every looping animation (breathing, hops, z's, typing dots, waving, bubble pulse, the mini clones) runs in Core Animation, which the window server plays without involving the app. SwiftUI only redraws for blinks and one-off moments. Measured on an Apple silicon MacBook Pro: 0–0.8% CPU in every state, about 55 MB of memory.

## License

MIT, see [LICENSE](LICENSE).

Claude Buddy is not affiliated with or endorsed by Anthropic. "Claude" and "Claude Code" are trademarks of Anthropic, PBC.
