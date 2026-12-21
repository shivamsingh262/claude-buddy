import AppKit

/// Whether Claude Code is set up to report to the buddy: the hook script in ~/.claude-buddy, and an
/// entry running it for every event in hooks/events.txt (the copy bundled with the app, so it
/// matches this version). Only reads ~/.claude/settings.json; changing it is install-hooks.sh's job.
@MainActor
enum HookRegistration {
    enum Status: Equatable {
        /// Every event runs the hook.
        case complete
        /// These events don't (all of them when there's no settings file yet).
        case missing([String])
        /// settings.json isn't a JSON object with a "hooks" object; install-hooks.sh won't touch it either.
        case unreadable
    }

    static let settingsFile = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")
    static let hookFile = Settings.configDirectory.appendingPathComponent("claude-buddy-hook.sh")
    static let approveFile = Settings.configDirectory.appendingPathComponent("claude-buddy-approve.sh")
    /// The hook, events list and install scripts that build.sh copies into the app's Resources.
    static let bundledHook = Bundle.main.resourceURL?.appendingPathComponent("hooks/claude-buddy-hook.sh")
    static let bundledApprove = Bundle.main.resourceURL?.appendingPathComponent("hooks/claude-buddy-approve.sh")
    static let bundledEvents = Bundle.main.resourceURL?.appendingPathComponent("hooks/events.txt")
    static let installScript = Bundle.main.resourceURL?.appendingPathComponent("scripts/install-hooks.sh")

    /// The event names in an events.txt: one per line, blank lines skipped.
    nonisolated static func events(fromList text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Checks settings.json the way install-hooks.sh does: an event counts when any of its entries
    /// has a hook whose command mentions claude-buddy-hook.sh. `settings` is nil when there's no file.
    nonisolated static func status(settings: Data?, events: [String]) -> Status {
        guard let settings, !settings.isEmpty else { return events.isEmpty ? .complete : .missing(events) }
        guard let json = try? JSONSerialization.jsonObject(with: settings) as? [String: Any] else { return .unreadable }
        let hooks: [String: Any]
        switch json["hooks"] {
        case nil, is NSNull: hooks = [:]
        case let object as [String: Any]: hooks = object
        default: return .unreadable
        }
        let missing = events.filter { event in
            let entries = hooks[event] as? [[String: Any]] ?? []
            return !entries.contains { entry in
                (entry["hooks"] as? [[String: Any]] ?? []).contains { ($0["command"] as? String)?.contains("claude-buddy-hook.sh") == true }
            }
        }
        return missing.isEmpty ? .complete : .missing(missing)
    }

    /// Whether settings.json has the opt-in approval hook (install-hooks.sh --with-approvals) on PermissionRequest.
    nonisolated static func approvalHookRegistered(settings: Data?) -> Bool {
        guard let settings, let json = try? JSONSerialization.jsonObject(with: settings) as? [String: Any],
              let hooks = json["hooks"] as? [String: Any], let entries = hooks["PermissionRequest"] as? [[String: Any]] else {
            return false
        }
        return entries.contains { entry in
            (entry["hooks"] as? [[String: Any]] ?? []).contains { ($0["command"] as? String)?.contains("claude-buddy-approve.sh") == true }
        }
    }

    enum ApprovalHook: Equatable {
        /// In settings.json, and the script is there and the same as this version's.
        case installed
        /// Registered, but the script in ~/.claude-buddy is missing or from another version.
        case needsUpdate
        case notInstalled
    }

    static func approvalHook() -> ApprovalHook {
        guard approvalHookRegistered(settings: try? Data(contentsOf: settingsFile)) else { return .notInstalled }
        guard FileManager.default.isExecutableFile(atPath: approveFile.path) else { return .needsUpdate }
        guard let bundled = bundledApprove.flatMap({ try? Data(contentsOf: $0) }) else { return .installed }
        return (try? Data(contentsOf: approveFile)) == bundled ? .installed : .needsUpdate
    }

    /// The current state on disk: the events this version needs, against ~/.claude/settings.json.
    static func current() -> (status: Status, eventCount: Int)? {
        guard let url = bundledEvents, let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let events = events(fromList: text)
        return (status(settings: try? Data(contentsOf: settingsFile), events: events), events.count)
    }

    enum HookScript: Equatable {
        case current, outdated, missing
    }

    /// Whether ~/.claude-buddy has the hook script, and the same one as this version of the app.
    static func hookScript() -> HookScript {
        guard FileManager.default.isExecutableFile(atPath: hookFile.path) else { return .missing }
        guard let bundled = bundledHook.flatMap({ try? Data(contentsOf: $0) }) else { return .current }
        return (try? Data(contentsOf: hookFile)) == bundled ? .current : .outdated
    }

    /// Opens Terminal running the bundled install-hooks.sh, which shows the diff and asks before it
    /// changes anything. Through a .command file, so Claude Buddy needs no permission to control Terminal.
    static func openInstallScript(arguments: [String] = []) -> Bool {
        guard let script = installScript, FileManager.default.fileExists(atPath: script.path),
              let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: TerminalFocus.terminal.bundleId) else {
            return false
        }
        let command = FileManager.default.temporaryDirectory.appendingPathComponent("claude-buddy-install-hooks.command")
        let quoted = "'" + script.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        do {
            // Arguments are ours alone (never user input): plain flags such as --with-approvals.
            let flags = arguments.map { " " + $0 }.joined()
            try Data("#!/bin/bash\nclear\n/bin/bash \(quoted)\(flags)\n".utf8).write(to: command, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: command.path)
        } catch {
            NSLog("Claude Buddy: writing \(command.path) failed: \(error)")
            return false
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([command], withApplicationAt: terminal, configuration: configuration) { _, error in
            if let error { NSLog("Claude Buddy: opening the install script failed: \(error)") }
        }
        return true
    }
}

/// Whether macOS lets Claude Buddy control a terminal by AppleScript (click-to-focus), asked
/// without ever showing the permission prompt.
@MainActor
enum AutomationPermission {
    enum Status: Equatable {
        case allowed, denied
        /// The user hasn't been asked yet; the first click (or Test) asks.
        case notAsked
        /// macOS can only tell while the app is running.
        case notRunning
        case notInstalled
        case unknown(Int)
    }

    static func status(for app: TerminalFocus.App) -> Status {
        guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleId) != nil else { return .notInstalled }
        guard TerminalFocus.running(app) != nil else { return .notRunning }
        let target = NSAppleEventDescriptor(bundleIdentifier: app.bundleId)
        let status = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, false)
        switch Int(status) {
        case Int(noErr): return .allowed
        case -1743: return .denied     // errAEEventNotPermitted
        case -1744: return .notAsked   // errAEEventWouldRequireUserConsent
        case -600: return .notRunning  // procNotFound
        default: return .unknown(Int(status))
        }
    }

    /// Sends the terminal a harmless AppleScript, so macOS asks for permission if it hasn't yet.
    /// Never launches the terminal.
    static func test(_ app: TerminalFocus.App) -> TerminalFocus.Result {
        guard TerminalFocus.running(app) != nil else { return .notRunning }
        let (_, error) = TerminalFocus.runAppleScript("with timeout of 5 seconds\ntell application id \"\(app.bundleId)\" to get name\nend timeout")
        return error ?? .focused
    }

    static let settingsPage = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!
}

/// Asks the app's own server for GET /health, the same way the hook reaches it.
enum ServerProbe {
    static func isListening(port: UInt16) async -> Bool {
        guard let url = URL(string: "http://127.0.0.1:\(port)/health") else { return false }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 2
        configuration.connectionProxyDictionary = [:]
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(from: url) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200 && String(decoding: data, as: UTF8.self).hasPrefix("ok")
    }
}
