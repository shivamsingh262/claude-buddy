import AppKit
import SwiftUI

/// The Setup & Health window: shown once on first launch, then from the menu. Checks the hook,
/// Claude Code's settings, the server and the terminal permissions, and offers to run the install
/// script in Terminal (where you see the diff and confirm). It never changes settings.json itself.
@MainActor
final class SetupWindowController {
    private static let shownKey = "setupShown"
    private let model: SetupModel
    private var window: NSWindow?

    init(port: @escaping () -> UInt16, serverProblem: @escaping () -> String?) {
        model = SetupModel(port: port, serverProblem: serverProblem)
    }

    func showOnFirstLaunch() {
        guard !UserDefaults.standard.bool(forKey: Self.shownKey) else { return }
        UserDefaults.standard.set(true, forKey: Self.shownKey)
        show()
    }

    func show() {
        if window == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SetupView(model: model) { [weak self] in
                self?.window?.close()
            }))
            window.title = "Claude Buddy Setup & Health"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        model.refresh()
        // An accessory app's window only comes forward if the app does.
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

@MainActor
final class SetupModel: ObservableObject {
    enum Level { case ok, warning, problem, info }

    struct Check: Identifiable {
        let id: String
        let title: String
        let detail: String
        let level: Level
        var terminal: TerminalFocus.App?
    }

    @Published private(set) var checks: [Check] = []
    @Published private(set) var hooksNeedInstall = false
    let canInstall = HookRegistration.installScript.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    private let port: () -> UInt16
    private let serverProblem: () -> String?

    init(port: @escaping () -> UInt16, serverProblem: @escaping () -> String?) {
        self.port = port
        self.serverProblem = serverProblem
    }

    func refresh() {
        var checks: [Check] = []
        let script = HookRegistration.hookScript()
        switch script {
        case .current: checks.append(Check(id: "hook", title: "Hook script", detail: "Installed in ~/.claude-buddy", level: .ok))
        case .outdated: checks.append(Check(id: "hook", title: "Hook script", detail: "From another version: install again to update it", level: .warning))
        case .missing: checks.append(Check(id: "hook", title: "Hook script", detail: "Not installed in ~/.claude-buddy", level: .problem))
        }

        var registered = false
        switch HookRegistration.current() {
        case nil:
            checks.append(Check(id: "settings", title: "Claude Code settings", detail: "This build has no hooks/events.txt to check against", level: .info))
            registered = true
        case let (.complete, count)?:
            checks.append(Check(id: "settings", title: "Claude Code settings", detail: "Hooked up for all \(count) events", level: .ok))
            registered = true
        case let (.missing(events), count)? where events.count == count:
            checks.append(Check(id: "settings", title: "Claude Code settings", detail: "No Claude Buddy hooks in ~/.claude/settings.json", level: .problem))
        case let (.missing(events), _)?:
            checks.append(Check(id: "settings", title: "Claude Code settings", detail: "Missing: \(events.joined(separator: ", "))", level: .warning))
        case (.unreadable, _)?:
            checks.append(Check(id: "settings", title: "Claude Code settings", detail: "~/.claude/settings.json isn't a valid settings file; fix it first", level: .problem))
        }
        hooksNeedInstall = script != .current || !registered

        // Optional, so never a problem: without it there's just no context and cost.
        switch StatusLineBridge.current() {
        case .installed:
            checks.append(Check(id: "statusline", title: "Status line bridge", detail: "Reporting context and cost", level: .ok))
        case .outdated:
            checks.append(Check(id: "statusline", title: "Status line bridge", detail: "From another version: install again to update it", level: .warning))
            hooksNeedInstall = true
        case .notInstalled(let own):
            checks.append(Check(id: "statusline", title: "Status line bridge (optional)",
                                detail: "Not installed, so no context or cost. install-hooks.sh adds it" + (own ? ", keeping your status line" : ""),
                                level: .info))
        }

        // Optional too: without it the terminal prompt is the only way to answer.
        let approvalsOn = UserDefaults.standard.bool(forKey: Settings.ApprovalKey.enabled)
        switch HookRegistration.approvalHook() {
        case .installed:
            checks.append(Check(id: "approvals", title: "Approve from the buddy (optional)",
                                detail: approvalsOn ? "On: permission prompts get Allow and Deny on the buddy"
                                                    : "Installed; turn it on in Settings › Advanced",
                                level: approvalsOn ? .ok : .info))
        case .needsUpdate:
            checks.append(Check(id: "approvals", title: "Approve from the buddy (optional)",
                                detail: "The approval hook is from another version: run install-hooks.sh --with-approvals again",
                                level: .warning))
        case .notInstalled:
            checks.append(Check(id: "approvals", title: "Approve from the buddy (optional)",
                                detail: approvalsOn ? "Turned on, but the approval hook isn't installed: Settings › Advanced installs it"
                                                    : "Not installed. Settings › Advanced adds it, or install-hooks.sh --with-approvals",
                                level: approvalsOn ? .warning : .info))
        }

        let port = port()
        if let problem = serverProblem() {
            checks.append(Check(id: "server", title: "Server", detail: problem, level: .problem))
        } else {
            checks.append(Check(id: "server", title: "Server", detail: "Checking 127.0.0.1:\(port)…", level: .info))
            Task {
                let listening = await ServerProbe.isListening(port: port)
                update("server", detail: listening ? "Listening on 127.0.0.1:\(port)" : "Not answering on 127.0.0.1:\(port)",
                       level: listening ? .ok : .problem)
            }
        }

        for app in [TerminalFocus.iTerm, TerminalFocus.terminal, TerminalFocus.cmux] {
            let status = AutomationPermission.status(for: app)
            // Few people have cmux: don't list it for everyone else.
            if app == TerminalFocus.cmux && status == .notInstalled { continue }
            let (detail, level): (String, Level) = switch status {
            case .allowed: ("Click-to-focus allowed", .ok)
            case .denied: ("Not allowed: turn it on in Privacy & Security › Automation", .problem)
            case .notAsked: ("Not asked yet: Test asks now (or your first click will)", .info)
            case .notRunning: ("Open it to check click-to-focus permission", .info)
            case .notInstalled: ("Not installed", .info)
            case .unknown(let code): ("Couldn't tell (\(code)); Test to try it", .info)
            }
            checks.append(Check(id: app.bundleId, title: app.name, detail: detail, level: level, terminal: app))
        }
        self.checks = checks
    }

    func test(_ app: TerminalFocus.App) {
        let result = AutomationPermission.test(app)
        refresh()
        if case .failed(let message) = result { update(app.bundleId, detail: message, level: .warning) }
    }

    func installHooks() {
        if !HookRegistration.openInstallScript() { NSSound.beep() }
    }

    private func update(_ id: String, detail: String, level: Level) {
        guard let index = checks.firstIndex(where: { $0.id == id }) else { return }
        let check = checks[index]
        checks[index] = Check(id: id, title: check.title, detail: detail, level: level, terminal: check.terminal)
    }
}

struct SetupView: View {
    @ObservedObject var model: SetupModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Claude Buddy shows your Claude Code sessions once Claude Code runs its hook. Here's how that's going.")
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(model.checks) { check in row(check) }
            }
            if model.hooksNeedInstall {
                Text("Install Hooks opens Terminal and runs install-hooks.sh, which shows what it would add to ~/.claude/settings.json and asks before changing it. Restart running Claude Code sessions afterwards.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Install Hooks…") { model.installHooks() }
                    .disabled(!model.canInstall)
                    .help(model.canInstall ? "Run install-hooks.sh in Terminal" : "This build doesn't include the install script")
                Spacer()
                Button("Check Again") { model.refresh() }
                Button("Done", action: close)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
        // Back from Terminal or System Settings: show what changed.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.refresh() }
    }

    private func row(_ check: SetupModel.Check) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            icon(check.level)
            VStack(alignment: .leading, spacing: 2) {
                Text(check.title).fontWeight(.medium)
                Text(check.detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if let app = check.terminal, check.level != .ok, TerminalFocus.running(app) != nil {
                Button("Test") { model.test(app) }.controlSize(.small)
            }
            if check.terminal != nil, check.level == .problem {
                Button("Open Settings") { NSWorkspace.shared.open(AutomationPermission.settingsPage) }.controlSize(.small)
            }
        }
    }

    @ViewBuilder
    private func icon(_ level: SetupModel.Level) -> some View {
        switch level {
        case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .warning: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .problem: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        case .info: Image(systemName: "info.circle").foregroundStyle(.secondary)
        }
    }
}
