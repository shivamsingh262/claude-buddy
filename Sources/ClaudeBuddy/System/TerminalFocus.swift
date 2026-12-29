import AppKit

/// Brings the terminal a Claude Code session runs in to the front.
///
/// - iTerm2: the exact window, tab and split pane (AppleScript, by iTerm2's session unique id).
/// - Terminal.app: the exact window and tab (AppleScript, by the tab's tty).
/// - WezTerm: the exact tab and pane (`wezterm cli activate-pane`), then the app.
/// - cmux: the exact window, workspace and panel (AppleScript, by the panel's surface id).
/// - Everything else we recognize (Ghostty, VS Code, Cursor, Warp, kitty, Alacritty, …): the app only.
///
/// Never launches a terminal that isn't running.
@MainActor
enum TerminalFocus {
    enum Result: Equatable {
        /// Switched to the session's own tab.
        case focused
        /// Brought the terminal app forward; it can't be told which tab.
        case activated
        case tabClosed
        case notRunning
        case notAuthorized
        /// The hook didn't say which terminal (e.g. an unknown one, or no terminal at all).
        case unknownTerminal
        case failed(String)
    }

    struct App: Equatable, Sendable {
        let bundleId: String
        let name: String
    }

    nonisolated static let iTerm = App(bundleId: "com.googlecode.iterm2", name: "iTerm2")
    nonisolated static let terminal = App(bundleId: "com.apple.Terminal", name: "Terminal")
    nonisolated static let wezTerm = App(bundleId: "com.github.wez.wezterm", name: "WezTerm")
    nonisolated static let cmux = App(bundleId: "com.cmuxterm.app", name: "cmux")
    nonisolated static let vsCode = App(bundleId: "com.microsoft.VSCode", name: "VS Code")

    /// $TERM_PROGRAM → app. "vscode" is left out: Cursor, Windsurf and friends set it too.
    nonisolated private static let byTermProgram: [String: App] = [
        "iTerm.app": iTerm,
        "Apple_Terminal": terminal,
        "WezTerm": wezTerm,
        "ghostty": App(bundleId: "com.mitchellh.ghostty", name: "Ghostty"),
        "WarpTerminal": App(bundleId: "dev.warp.Warp-Stable", name: "Warp"),
        "Hyper": App(bundleId: "co.zeit.hyper", name: "Hyper"),
        "zed": App(bundleId: "dev.zed.Zed", name: "Zed"),
    ]

    /// Apps we accept from $__CFBundleIdentifier. Only these: any other app is not a terminal we
    /// know how to bring forward (and the value comes from the environment, so don't trust it).
    nonisolated private static let byBundleId: [String: App] = {
        var apps = Dictionary(byTermProgram.values.map { ($0.bundleId, $0) }, uniquingKeysWith: { a, _ in a })
        for app in [
            cmux,
            vsCode,
            App(bundleId: "com.microsoft.VSCodeInsiders", name: "VS Code Insiders"),
            App(bundleId: "com.vscodium", name: "VSCodium"),
            App(bundleId: "com.todesktop.230313mzl4w4u92", name: "Cursor"),
            App(bundleId: "com.exafunction.windsurf", name: "Windsurf"),
            App(bundleId: "net.kovidgoyal.kitty", name: "kitty"),
            App(bundleId: "org.alacritty", name: "Alacritty"),
            App(bundleId: "dev.warp.Warp-Preview", name: "Warp"),
            App(bundleId: "com.mitchellh.ghostty.tip", name: "Ghostty"),
        ] { apps[app.bundleId] = app }
        return apps
    }()

    /// Which app the session's terminal is. $TERM_PROGRAM wins when it names a terminal; inside tmux
    /// or VS Code-family editors (where it says "tmux" or "vscode") the launching app's bundle id
    /// decides. Old hooks send only the iTerm2 session id.
    ///
    /// cmux is built on Ghostty and says "ghostty" too, so there the bundle id decides. It's only
    /// believed with that, "tmux" or no $TERM_PROGRAM: a different terminal or editor started from a
    /// cmux shell can inherit cmux's variables. For the same reason a surface id alone means nothing.
    nonisolated static func app(for info: TerminalInfo) -> App? {
        if info.bundleId == cmux.bundleId {
            switch info.termProgram {
            case nil, "ghostty", "tmux": return cmux
            case "vscode": return vsCode
            default: break
            }
        }
        if let program = info.termProgram, let app = byTermProgram[program] { return app }
        if let id = info.bundleId, let app = byBundleId[id] { return app }
        if info.termProgram == "vscode" { return vsCode }
        if info.itermSessionId != nil && info.termProgram == nil { return iTerm }
        return nil
    }

    static func focus(_ info: TerminalInfo) async -> (Result, App?) {
        guard let app = app(for: info) else { return (.unknownTerminal, nil) }
        // tmux's tty and panes are its own, not the terminal's: only the app can be brought forward.
        // (iTerm2's session id is inherited from where the tmux server started, as before. So is cmux's
        // surface id, but that panel may be closed, or showing something else, while tmux lives on.)
        let inTmux = info.termProgram == "tmux"
        switch app {
        case iTerm where info.itermSessionId != nil:
            return (ITermFocus.focus(uniqueId: info.itermSessionId!), app)
        case terminal where info.tty != nil && !inTmux:
            return (TerminalAppFocus.focus(tty: info.tty!), app)
        case wezTerm where info.weztermPane != nil && !inTmux:
            guard let running = running(app) else { return (.notRunning, app) }
            await WezTermFocus.activatePane(info.weztermPane!, wezTermApp: running)
            return (activate(app), app)
        case cmux where info.cmuxSurfaceId != nil && !inTmux:
            return (CmuxFocus.focus(surfaceId: info.cmuxSurfaceId!), app)
        default:
            return (activate(app), app)
        }
    }

    /// Brings a running app to the front (all its windows' order kept), without ever launching it.
    static func activate(_ app: App) -> Result {
        guard let running = running(app), let url = running.bundleURL else { return .notRunning }
        // NSRunningApplication.activate() is only a request on macOS 14+, and is ignored when it
        // comes from an app that isn't active (Claude Buddy never is). Opening the running app
        // through LaunchServices activates it like a Dock click.
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
            if let error { NSLog("Claude Buddy: activating \(app.name) failed: \(error)") }
        }
        return .activated
    }

    static func running(_ app: App) -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleId).first
    }

    /// Runs AppleScript in-process and maps the usual errors. NSAppleScript must run on the main thread.
    static func runAppleScript(_ source: String) -> (output: String?, error: Result?) {
        var error: NSDictionary?
        guard let script = NSAppleScript(source: source) else { return (nil, .failed("could not create script")) }
        let output = script.executeAndReturnError(&error)
        if let error {
            let code = error[NSAppleScript.errorNumber] as? Int ?? 0
            switch code {
            case -1743: return (nil, .notAuthorized)   // errAEEventNotPermitted: Automation permission denied
            case -600: return (nil, .notRunning)       // procNotFound: quit between our check and the script
            default: return (nil, .failed(error[NSAppleScript.errorMessage] as? String ?? "AppleScript error \(code)"))
            }
        }
        return (output.stringValue, nil)
    }
}

/// Terminal.app: selects the tab whose tty is the session's, raises its window, activates Terminal.
@MainActor
enum TerminalAppFocus {
    static func focus(tty: String) -> TerminalFocus.Result {
        guard let source = script(tty: tty) else { return .tabClosed }
        guard TerminalFocus.running(TerminalFocus.terminal) != nil else { return .notRunning }
        let (output, error) = TerminalFocus.runAppleScript(source)
        if let error { return error }
        return output == "focused" ? .focused : .tabClosed
    }

    /// The script that selects the tab, or nil for a tty that doesn't look like Terminal's.
    nonisolated static func script(tty: String) -> String? {
        // The tty is pasted into the script source, so only accept what Terminal's ttys look like.
        guard TerminalInfo.matches(tty, TerminalInfo.ttyPattern) else { return nil }
        return """
        with timeout of 5 seconds
            tell application id "\(TerminalFocus.terminal.bundleId)"
                repeat with w in windows
                    repeat with t in tabs of w
                        if (tty of t) is "\(tty)" then
                            try
                                if miniaturized of w then set miniaturized of w to false
                            end try
                            set selected tab of w to t
                            set index of w to 1
                            activate
                            return "focused"
                        end if
                    end repeat
                end repeat
            end tell
        end timeout
        return "missing"
        """
    }
}

/// cmux: focuses the terminal panel with the session's surface id, which selects its workspace and
/// raises its window. AppleScript rather than cmux's own CLI, whose socket by default only accepts
/// processes started inside cmux.
@MainActor
enum CmuxFocus {
    static func focus(surfaceId: String) -> TerminalFocus.Result {
        guard let source = script(surfaceId: surfaceId) else { return .tabClosed }
        guard TerminalFocus.running(TerminalFocus.cmux) != nil else { return .notRunning }
        let (output, error) = TerminalFocus.runAppleScript(source)
        if let error { return error }
        return output == "focused" ? .focused : .tabClosed
    }

    /// The script that focuses the panel, or nil for an ID that isn't a UUID.
    nonisolated static func script(surfaceId: String) -> String? {
        // The ID is pasted into the script source, so only accept what cmux's surface IDs look like.
        guard TerminalInfo.matches(surfaceId, TerminalInfo.cmuxSurfacePattern) else { return nil }
        return """
        with timeout of 5 seconds
            tell application id "\(TerminalFocus.cmux.bundleId)"
                repeat with t in terminals
                    if (id of t) is "\(surfaceId)" then
                        focus t
                        activate
                        return "focused"
                    end if
                end repeat
            end tell
        end timeout
        return "missing"
        """
    }
}

/// WezTerm: `wezterm cli activate-pane` switches its window to the pane's tab and focuses the pane.
/// It doesn't raise the window or the app, so the caller activates WezTerm afterwards.
enum WezTermFocus {
    static func activatePane(_ pane: String, wezTermApp: NSRunningApplication) async {
        guard let arguments = arguments(pane: pane),
              let cli = wezTermApp.bundleURL?.appendingPathComponent("Contents/MacOS/wezterm"),
              FileManager.default.isExecutableFile(atPath: cli.path) else { return }
        await Task.detached {
            let process = Process()
            process.executableURL = cli
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                NSLog("Claude Buddy: wezterm cli failed to start: \(error)")
                return
            }
            // Don't hang on a wedged WezTerm: give it two seconds.
            let deadline = Date().addingTimeInterval(2)
            while process.isRunning && Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
            if process.isRunning { process.terminate() }
        }.value
    }

    /// The `wezterm` arguments, or nil for a pane that isn't a pane number.
    static func arguments(pane: String) -> [String]? {
        // Passed as a process argument (no shell), but still only accept a pane number.
        guard TerminalInfo.matches(pane, TerminalInfo.weztermPanePattern) else { return nil }
        return ["cli", "activate-pane", "--pane-id", pane]
    }
}
