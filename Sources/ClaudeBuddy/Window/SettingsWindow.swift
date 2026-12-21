import AppKit
import SwiftUI

/// The Settings window (⌘, in the menu): every preference in one place, in five tabs. The controls
/// bind straight to `Settings` (and `UpdateChecker`), so the window and the menu always agree.
@MainActor
final class SettingsWindowController {
    private let settings: Settings
    private let updates: UpdateChecker
    private let model: SettingsModel
    private var window: NSWindow?

    init(settings: Settings, updates: UpdateChecker, actions: SettingsModel.Actions) {
        self.settings = settings
        self.updates = updates
        model = SettingsModel(actions: actions)
    }

    func show() {
        if window == nil {
            let window = NSWindow(contentViewController: Self.makeTabs(settings: settings, updates: updates, model: model))
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        model.refresh()
        model.resetPort()
        // An accessory app's window only comes forward if the app does.
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    /// The server, the hotkey or the login item changed behind the window's back.
    func refresh() {
        model.refresh()
    }

    /// A tab per `SettingsTab` in the toolbar, like most Mac apps' settings. The window takes each
    /// tab's size as you switch.
    static func makeTabs(settings: Settings, updates: UpdateChecker, model: SettingsModel) -> NSTabViewController {
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar
        for tab in SettingsTab.allCases {
            let host = NSHostingController(rootView: SettingsView(tab: tab, settings: settings, updates: updates, model: model))
            host.sizingOptions = .preferredContentSize
            // The tab controller makes the selected tab's title the window's.
            host.title = tab.label
            let item = NSTabViewItem(viewController: host)
            item.label = tab.label
            item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: tab.label)
            tabs.addTabViewItem(item)
        }
        return tabs
    }
}

enum SettingsTab: CaseIterable {
    case general, position, alerts, mac, advanced

    var label: String {
        switch self {
        case .general: "General"
        case .position: "Position"
        case .alerts: "Alerts"
        case .mac: "Mac"
        case .advanced: "Advanced"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .position: "macwindow"
        case .alerts: "bell"
        case .mac: "laptopcomputer"
        case .advanced: "wrench.and.screwdriver"
        }
    }
}

/// What the Settings window shows that isn't a preference: the server, the hotkey, the login item
/// and buddies.json, refreshed when the window opens and when they change.
@MainActor
final class SettingsModel: ObservableObject {
    struct Actions {
        var port: () -> UInt16
        var serverProblem: () -> String?
        /// Another app already has the jump hotkey.
        var hotKeyTaken: () -> Bool
        /// Saves the port and restarts the server on it.
        var listen: (UInt16) -> Void
        var useFreePort: () -> Void
        var notify: (String, String) -> Void
        var showSetup: () -> Void
    }

    let actions: Actions
    let canInstallHooks = HookRegistration.installScript.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    @Published private(set) var port = Settings.defaultPort
    @Published private(set) var serverProblem: String?
    @Published private(set) var hotKeyTaken = false
    @Published private(set) var loginEnabled = false
    @Published private(set) var buddyMapExists = false
    @Published private(set) var approvalHook = HookRegistration.ApprovalHook.notInstalled
    /// The port field, as typed.
    @Published var portText = ""

    init(actions: Actions) {
        self.actions = actions
        refresh()
        resetPort()
    }

    func refresh() {
        port = actions.port()
        serverProblem = actions.serverProblem()
        hotKeyTaken = actions.hotKeyTaken()
        loginEnabled = LoginItem.isEnabled
        buddyMapExists = FileManager.default.fileExists(atPath: Settings.buddyMapFile.path)
        approvalHook = HookRegistration.approvalHook()
    }

    /// Opens Terminal on install-hooks.sh --with-approvals, which shows what it adds and asks first.
    func installApprovalHook() {
        if !HookRegistration.openInstallScript(arguments: ["--with-approvals"]) { NSSound.beep() }
    }

    func resetPort() {
        portText = "\(port)"
    }

    /// The typed port, if it's one the hook accepts.
    var typedPort: UInt16? {
        Int(portText.trimmingCharacters(in: .whitespaces)).flatMap { Settings.portRange.contains($0) ? UInt16($0) : nil }
    }

    /// Something to apply: a new port, or the same one again after it failed.
    var canApplyPort: Bool {
        typedPort.map { $0 != port || serverProblem != nil } ?? false
    }

    func applyPort() {
        guard canApplyPort, let port = typedPort else { return }
        actions.listen(port)
        refresh()
        resetPort()
    }

    func setLoginEnabled(_ enabled: Bool) {
        if let notice = LoginItem.change(to: enabled) { actions.notify(notice.title, notice.subtitle) }
        refresh()
    }

    /// Shows buddies.json in Finder, first writing a small example if there's none yet.
    func revealBuddyMap() {
        let file = Settings.buddyMapFile
        if !FileManager.default.fileExists(atPath: file.path) {
            let example = "{\n  \"my-repo\": \"bolt\",\n  \"~/scratch\": \"pip\"\n}\n"
            do {
                try FileManager.default.createDirectory(at: Settings.configDirectory, withIntermediateDirectories: true)
                try Data(example.utf8).write(to: file, options: .withoutOverwriting)
            } catch {
                NSLog("Claude Buddy: writing \(file.path) failed: \(error)")
                actions.notify("Couldn't create buddies.json", "~/.claude-buddy")
                return
            }
            refresh()
        }
        NSWorkspace.shared.activateFileViewerSelecting([file])
    }
}

struct SettingsView: View {
    let tab: SettingsTab
    @ObservedObject var settings: Settings
    @ObservedObject var updates: UpdateChecker
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            switch tab {
            case .general: general
            case .position: position
            case .alerts: alerts
            case .mac: MacSettingsSections(settings: settings)
            case .advanced: advanced
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        // Back from System Settings or Finder: show what changed.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.refresh() }
    }

    // MARK: General

    @ViewBuilder private var general: some View {
        Section {
            Picker(selection: buddy) {
                ForEach(BuddyCharacter.allCases) { character in
                    Text(character.displayName).tag(character)
                }
            } label: {
                HStack(spacing: 10) {
                    Image(nsImage: BuddyPreviews.image(for: settings.defaultCharacter))
                        .resizable()
                        .frame(width: 48 * 160 / 140, height: 48)
                    Text("Buddy")
                }
            }
            Toggle(isOn: $settings.surpriseMe) {
                labeled("Surprise Me", "A random buddy each time Claude Buddy starts")
            }
        } footer: {
            if settings.shownCharacter != settings.defaultCharacter {
                footnote("\(settings.shownCharacter.displayName) is on screen now, for the top session's project in buddies.json (see Advanced).")
            }
        }
        Section {
            Picker("Size", selection: $settings.size) {
                ForEach(Settings.Size.allCases) { size in Text(size.label).tag(size) }
            }
            .pickerStyle(.segmented)
        }
        Section {
            Toggle(isOn: Binding(get: { model.loginEnabled }, set: { model.setLoginEnabled($0) })) {
                labeled("Launch at Login", "Turn it on from the copy in ~/Applications, so the login item doesn't move")
            }
            Toggle(isOn: $updates.automatic) {
                labeled("Check for Updates Automatically",
                        UpdateChecker.repository == nil
                            ? "This build has no update check"
                            : "At launch and once a day, asks GitHub for the latest release. Nothing is downloaded")
            }
            .disabled(UpdateChecker.repository == nil)
        }
    }

    /// Picking a buddy turns Surprise Me off, as in the menu.
    private var buddy: Binding<BuddyCharacter> {
        Binding(get: { settings.character }, set: { character in
            settings.surpriseMe = false
            settings.character = character
        })
    }

    // MARK: Position

    @ViewBuilder private var position: some View {
        Section {
            Picker("Position", selection: $settings.placement) {
                ForEach(Placement.allCases) { placement in Text(placement.label).tag(placement) }
            }
            Toggle(isOn: $settings.followActiveScreen) {
                labeled("Follow the Active Screen", "Move to the same corner of the screen you're working on")
            }
            .disabled(settings.placement == .free)
            Toggle(isOn: $settings.hideInFullScreen) {
                labeled("Hide in Full Screen", "While a full-screen app or a slideshow covers the buddy's screen")
            }
        } footer: {
            footnote("Dragging the buddy puts it back to Stay Where I Put It.")
        }
        Section("Ghost Mode") {
            Toggle(isOn: $settings.ghostMode) {
                labeled("Fade and Click Through When Idle", "Until a session is done or needs you. Hovering won't show the list then")
            }
            Picker("Opacity When Idle", selection: $settings.idleOpacity) {
                ForEach(Settings.idleOpacities, id: \.self) { opacity in Text("\(Int(opacity * 100))%").tag(opacity) }
            }
            .pickerStyle(.segmented)
            .disabled(!settings.ghostMode)
        }
        Section("Jump Hotkey") {
            Picker(selection: $settings.hotKey) {
                ForEach(Settings.HotKeyPreset.allCases) { preset in Text(preset.label).tag(preset) }
            } label: {
                labeled("Jump to the Most Urgent Session", "From any app, like clicking the buddy")
            }
            if model.hotKeyTaken {
                Label("\(settings.hotKey.label) is taken by another app", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
        }
    }

    // MARK: Alerts

    @ViewBuilder private var alerts: some View {
        Section("Sounds") {
            Toggle("Mute Sounds", isOn: Binding(get: { !settings.soundsEnabled }, set: { settings.soundsEnabled = !$0 }))
            soundPicker("When Done", selection: $settings.doneSound)
            soundPicker("When It Needs You", selection: $settings.attentionSound)
        }
        Section {
            Toggle("Notify When It Needs You", isOn: $settings.notifyAttention)
            Toggle("Notify When Done", isOn: $settings.notifyDone)
        } header: {
            Text("Notifications")
        } footer: {
            footnote(Notifications.isAvailable
                     ? "macOS asks for permission the first time you turn one on. Click one to jump to its session."
                     : "Notifications need the app bundle (scripts/build.sh).")
        }
        .disabled(!Notifications.isAvailable)
        Section {
            Toggle(isOn: $settings.remindersEnabled) {
                labeled("Remind If Not Answered", "Again after 5 minutes, then every 10 minutes (three times at most)")
            }
            Toggle(isOn: $settings.quietWhenTerminalFrontmost) {
                labeled("Quiet When Its Terminal Is in Front", "No sound or notification while you're looking at the session")
            }
        }
        CostCapSection(settings: settings)
    }

    /// None, then every system sound, with a button to hear the one picked.
    private func soundPicker(_ title: String, selection: Binding<String>) -> some View {
        HStack {
            Picker(title, selection: selection) {
                Text("None").tag("")
                Divider()
                ForEach(Sounds.available, id: \.self) { name in Text(name).tag(name) }
            }
            Button {
                Sounds.play(selection.wrappedValue)
            } label: {
                Image(systemName: "play.fill")
            }
            .buttonStyle(.borderless)
            .disabled(selection.wrappedValue.isEmpty)
            .help("Play")
            .accessibilityLabel("Play \(title.lowercased()) sound")
        }
    }

    // MARK: Advanced

    @ViewBuilder private var advanced: some View {
        Section {
            LabeledContent("Port") {
                HStack {
                    TextField("Port", text: $model.portText)
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(width: 70)
                        .onSubmit { model.applyPort() }
                    Button("Apply") { model.applyPort() }
                        .disabled(!model.canApplyPort)
                }
            }
            if model.typedPort == nil {
                Label("Pick a port from \(Settings.portRange.lowerBound) to \(Settings.portRange.upperBound)",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            if let problem = model.serverProblem {
                LabeledContent {
                    Button("Switch to a Free Port") { model.actions.useFreePort() }
                } label: {
                    Label(problem, systemImage: "xmark.circle.fill").foregroundStyle(.red)
                }
            } else {
                LabeledContent("Server", value: "On 127.0.0.1:\(model.port)")
            }
        } header: {
            Text("Server")
        } footer: {
            footnote("Saved in ~/.claude-buddy/port, which the hook reads on every run; Apply restarts the server there. The default is \(Settings.defaultPort).")
        }
        Section {
            LabeledContent("buddies.json") {
                Text(Settings.buddyMapFile.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                    .textSelection(.enabled)
            }
            HStack {
                Spacer()
                Button(model.buddyMapExists ? "Reveal in Finder" : "Create Example") { model.revealBuddyMap() }
            }
        } header: {
            Text("A Buddy per Project")
        } footer: {
            footnote("Maps project folders to buddy ids: \(BuddyCharacter.allCases.map(\.id).joined(separator: ", ")).")
        }
        CIStatusSettings()
        approvalsSection
        Section {
            LabeledContent {
                Button("Setup & Health…") { model.actions.showSetup() }
            } label: {
                labeled("Hooks and Permissions", "Check that Claude Code reaches the buddy")
            }
        }
    }

    @ViewBuilder private var approvalsSection: some View {
        Section {
            Toggle("Allow and Deny on the Buddy", isOn: $settings.approvalsEnabled)
            if model.approvalHook != .installed {
                LabeledContent {
                    Button(model.approvalHook == .notInstalled ? "Install…" : "Update…") { model.installApprovalHook() }
                        .disabled(!model.canInstallHooks)
                } label: {
                    Label(model.approvalHook == .notInstalled ? "The approval hook isn't installed" : "The approval hook is out of date",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(settings.approvalsEnabled ? .orange : .secondary)
                }
            }
        } header: {
            Text("Approve From the Buddy")
        } footer: {
            footnote("A permission prompt gets Allow Once and Deny buttons above the buddy, as well as in the terminal, where you can still answer: the first answer wins. The command, path or URL it asks about is sent to this app on this Mac only, and kept in memory while the card is up. Nothing is ever allowed without your click. Off by default.")
        }
    }

    // MARK: Pieces

    private func labeled(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(detail).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func footnote(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
