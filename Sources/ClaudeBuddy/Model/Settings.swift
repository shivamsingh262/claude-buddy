import AppKit

/// User preferences, persisted in UserDefaults.
@MainActor
final class Settings: ObservableObject {
    enum Size: String, CaseIterable, Identifiable {
        case small, medium, large

        var id: String { rawValue }
        var height: CGFloat {
            switch self {
            case .small: 100
            case .medium: 120
            case .large: 140
            }
        }
        var label: String { rawValue.capitalized }
    }

    /// Shortcuts offered for jumping to the most urgent session (key codes in `System/HotKey.swift`).
    enum HotKeyPreset: String, CaseIterable, Identifiable {
        case off, controlOptionB, controlOptionCommandB, controlShiftB, controlOptionJ

        var id: String { rawValue }
        var label: String {
            switch self {
            case .off: "Off"
            case .controlOptionB: "⌃⌥B"
            case .controlOptionCommandB: "⌃⌥⌘B"
            case .controlShiftB: "⌃⇧B"
            case .controlOptionJ: "⌃⌥J"
            }
        }
    }

    /// How faded the buddy is in ghost mode.
    static let idleOpacities: [Double] = [0.25, 0.5, 0.75]

    static let defaultPort: UInt16 = 47821
    /// The ports the hook accepts in ~/.claude-buddy/port.
    static let portRange: ClosedRange<Int> = 1024...65535
    /// Shared with the hook script: ~/.claude-buddy/port overrides the port for both.
    static let configDirectory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude-buddy")

    private enum Key {
        static let size = "buddySize"
        static let sounds = "soundsEnabled"
        static let origin = "windowOrigin"
        static let visible = "buddyVisible"
        static let character = "character"
        static let hotKey = "hotKey"
        static let placement = "placement"
        static let followActiveScreen = "followActiveScreen"
        static let hideInFullScreen = "hideInFullScreen"
        static let ghostMode = "ghostMode"
        static let idleOpacity = "idleOpacity"
        static let surpriseMe = "surpriseMe"
    }

    private let defaults: UserDefaults

    @Published var size: Size {
        didSet { defaults.set(size.rawValue, forKey: Key.size) }
    }

    @Published var soundsEnabled: Bool {
        didSet { defaults.set(soundsEnabled, forKey: Key.sounds) }
    }

    /// The buddy picked in the menu. What's on screen is `shownCharacter`.
    @Published var character: BuddyCharacter {
        didSet {
            defaults.set(character.id, forKey: Key.character)
            updateShownCharacter()
        }
    }

    /// Show a random buddy (`surpriseCharacter`) instead of the picked one; a new one at each launch.
    @Published var surpriseMe: Bool {
        didSet {
            defaults.set(surpriseMe, forKey: Key.surpriseMe)
            updateShownCharacter()
        }
    }

    /// This launch's random buddy, for Surprise Me.
    let surpriseCharacter: BuddyCharacter

    /// The buddy shown when buddies.json has none for the top session's project.
    var defaultCharacter: BuddyCharacter { surpriseMe ? surpriseCharacter : character }

    /// The buddy on screen and in the menu bar: the top session's project buddy from
    /// ~/.claude-buddy/buddies.json (see `BuddyMap`), or else `defaultCharacter`. Publishes only
    /// when the buddy actually changes.
    @Published private(set) var shownCharacter: BuddyCharacter

    static let buddyMapFile = configDirectory.appendingPathComponent("buddies.json")
    private var buddyMap = BuddyMap()
    private var buddyMapDate: Date?
    private var topCwd: String?

    @Published var buddyVisible: Bool {
        didSet { defaults.set(buddyVisible, forKey: Key.visible) }
    }

    @Published var hotKey: HotKeyPreset {
        didSet { defaults.set(hotKey.rawValue, forKey: Key.hotKey) }
    }

    @Published var placement: Placement {
        didSet { defaults.set(placement.rawValue, forKey: Key.placement) }
    }

    /// With a corner placement: that corner of the screen you're working on, not the main one.
    @Published var followActiveScreen: Bool {
        didSet { defaults.set(followActiveScreen, forKey: Key.followActiveScreen) }
    }

    @Published var hideInFullScreen: Bool {
        didSet { defaults.set(hideInFullScreen, forKey: Key.hideInFullScreen) }
    }

    /// While nothing needs you, the buddy fades to `idleOpacity` and lets clicks through.
    @Published var ghostMode: Bool {
        didSet { defaults.set(ghostMode, forKey: Key.ghostMode) }
    }

    @Published var idleOpacity: Double {
        didSet { defaults.set(idleOpacity, forKey: Key.idleOpacity) }
    }

    var port: UInt16 {
        let file = Self.configDirectory.appendingPathComponent("port")
        guard let text = try? String(contentsOf: file, encoding: .utf8),
              let port = UInt16(text.trimmingCharacters(in: .whitespacesAndNewlines)), Self.portRange.contains(Int(port)) else {
            return Self.defaultPort
        }
        return port
    }

    /// Saves the port for both the app and the hook, which re-reads the file on every run.
    static func savePort(_ port: UInt16) throws {
        precondition(portRange.contains(Int(port)))
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        try Data("\(port)\n".utf8).write(to: configDirectory.appendingPathComponent("port"), options: .atomic)
    }

    /// Bottom-left of the buddy's column (the window minus the mini clones' room), in screen coordinates.
    var windowOrigin: NSPoint? {
        get { defaults.string(forKey: Key.origin).map(NSPointFromString) }
        set { defaults.set(newValue.map(NSStringFromPoint), forKey: Key.origin) }
    }

    /// `defaults` is the app's own unless a snapshot draws the Settings window from a scratch domain.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        size = Size(rawValue: defaults.string(forKey: Key.size) ?? "") ?? .medium
        soundsEnabled = defaults.object(forKey: Key.sounds) as? Bool ?? true
        buddyVisible = defaults.object(forKey: Key.visible) as? Bool ?? true
        // A buddy from a pack that is no longer built in falls back to Mochi, but stays saved.
        character = BuddyCharacter(id: defaults.string(forKey: Key.character) ?? "") ?? .mochi
        hotKey = HotKeyPreset(rawValue: defaults.string(forKey: Key.hotKey) ?? "") ?? .controlOptionB
        placement = Placement(rawValue: defaults.string(forKey: Key.placement) ?? "") ?? .free
        followActiveScreen = defaults.bool(forKey: Key.followActiveScreen)
        hideInFullScreen = defaults.bool(forKey: Key.hideInFullScreen)
        ghostMode = defaults.bool(forKey: Key.ghostMode)
        idleOpacity = defaults.object(forKey: Key.idleOpacity) as? Double ?? 0.5
        surpriseMe = defaults.bool(forKey: Key.surpriseMe)
        surpriseCharacter = BuddyCharacter.allCases.randomElement() ?? .mochi
        shownCharacter = .mochi
        updateShownCharacter()
        loadAlerts()
        loadMac()
        loadCostCap()
        loadApprovals()
    }

    /// Shows the buddy for the top session's folder (nil when there are no sessions). Called on
    /// every session change, so it also picks up edits to buddies.json.
    func showBuddy(forCwd cwd: String?) {
        topCwd = cwd
        updateShownCharacter()
    }

    private func updateShownCharacter() {
        let date = (try? FileManager.default.attributesOfItem(atPath: Self.buddyMapFile.path))?[.modificationDate] as? Date
        if date != buddyMapDate {
            buddyMapDate = date
            buddyMap = date == nil ? BuddyMap() : BuddyMap.load(from: Self.buddyMapFile)
        }
        let shown = topCwd.flatMap { buddyMap.character(forCwd: $0) } ?? defaultCharacter
        if shown != shownCharacter { shownCharacter = shown }
    }

    // MARK: Alerts (sounds per state, notifications, reminders)

    private enum AlertKey {
        static let doneSound = "doneSound"
        static let attentionSound = "attentionSound"
        static let notifyAttention = "notifyAttention"
        static let notifyDone = "notifyDone"
        static let reminders = "remindersEnabled"
        static let quietInFront = "quietWhenTerminalFrontmost"
    }

    /// A system sound name (see `Sounds.available`), or "" for none.
    @Published var doneSound = "Glass" {
        didSet { defaults.set(doneSound, forKey: AlertKey.doneSound) }
    }

    /// Played for "Need you!" and for errors.
    @Published var attentionSound = "Ping" {
        didSet { defaults.set(attentionSound, forKey: AlertKey.attentionSound) }
    }

    /// macOS notifications for "Need you!" and errors. Off until the user turns them on.
    @Published var notifyAttention = false {
        didSet { defaults.set(notifyAttention, forKey: AlertKey.notifyAttention) }
    }

    @Published var notifyDone = false {
        didSet { defaults.set(notifyDone, forKey: AlertKey.notifyDone) }
    }

    /// Replays the sound (and notification) for a "Need you!" nobody answered; see `ReminderSchedule`.
    @Published var remindersEnabled = true {
        didSet { defaults.set(remindersEnabled, forKey: AlertKey.reminders) }
    }

    /// No sound or notification while the session's own terminal is the frontmost app.
    @Published var quietWhenTerminalFrontmost = false {
        didSet { defaults.set(quietWhenTerminalFrontmost, forKey: AlertKey.quietInFront) }
    }

    func sound(for state: BuddyState) -> String {
        state == .attention ? attentionSound : doneSound
    }

    func notifies(_ state: BuddyState) -> Bool {
        state == .attention ? notifyAttention : notifyDone
    }

    private func loadAlerts() {
        doneSound = defaults.string(forKey: AlertKey.doneSound) ?? "Glass"
        attentionSound = defaults.string(forKey: AlertKey.attentionSound) ?? "Ping"
        notifyAttention = defaults.bool(forKey: AlertKey.notifyAttention)
        notifyDone = defaults.bool(forKey: AlertKey.notifyDone)
        remindersEnabled = defaults.object(forKey: AlertKey.reminders) as? Bool ?? true
        quietWhenTerminalFrontmost = defaults.bool(forKey: AlertKey.quietInFront)
    }

    // MARK: Mac (keep awake, low battery, calls; see MacConditions)

    private enum MacKey {
        static let keepAwake = "keepAwakeWhileWorking"
        static let lowBattery = "lowBatteryWarning"
        static let lowBatteryThreshold = "lowBatteryThreshold"
        static let quietDuringCalls = "quietDuringCalls"
    }

    /// The battery levels offered for the low-battery warning, in percent.
    static let lowBatteryThresholds = [10, 15, 20, 25]

    /// Keeps the Mac from idle-sleeping while a session works (see `KeepAwake`).
    @Published var keepAwakeWhileWorking = true {
        didSet { defaults.set(keepAwakeWhileWorking, forKey: MacKey.keepAwake) }
    }

    /// On battery at `lowBatteryThreshold` percent or less while a session works: a low-battery prop,
    /// and a notification if Notify When It Needs You is on.
    @Published var lowBatteryWarning = true {
        didSet { defaults.set(lowBatteryWarning, forKey: MacKey.lowBattery) }
    }

    @Published var lowBatteryThreshold = 15 {
        didSet { defaults.set(lowBatteryThreshold, forKey: MacKey.lowBatteryThreshold) }
    }

    /// While the microphone or camera is in use: no sounds, and the buddy fades like in ghost mode.
    /// Leaves `soundsEnabled` and `ghostMode` as they are.
    @Published var quietDuringCalls = true {
        didSet { defaults.set(quietDuringCalls, forKey: MacKey.quietDuringCalls) }
    }

    private func loadMac() {
        keepAwakeWhileWorking = defaults.object(forKey: MacKey.keepAwake) as? Bool ?? true
        lowBatteryWarning = defaults.object(forKey: MacKey.lowBattery) as? Bool ?? true
        let threshold = defaults.integer(forKey: MacKey.lowBatteryThreshold)
        lowBatteryThreshold = Self.lowBatteryThresholds.contains(threshold) ? threshold : 15
        quietDuringCalls = defaults.object(forKey: MacKey.quietDuringCalls) as? Bool ?? true
    }

    // MARK: Approvals (see Approvals.swift)

    /// The UserDefaults key, also read by the Setup window.
    enum ApprovalKey {
        static let enabled = "approvalsEnabled"
    }

    /// Permission prompts get Allow and Deny buttons on the buddy. Off until you turn it on, and it
    /// needs the approval hook (install-hooks.sh --with-approvals); the terminal prompt always still works.
    @Published var approvalsEnabled = false {
        didSet { defaults.set(approvalsEnabled, forKey: ApprovalKey.enabled) }
    }

    private func loadApprovals() {
        approvalsEnabled = defaults.bool(forKey: ApprovalKey.enabled)
    }

    // MARK: Cost cap (see SessionUsage.swift)

    /// UserDefaults keys, shared with the session list's rows, which read them directly.
    enum CostCapKey {
        static let enabled = "costCapEnabled"
        static let amount = "costCapUSD"
    }

    static let defaultCostCap: Double = 5

    /// Past `costCapUSD`, a session's row turns orange and the buddy shows a "$". Off by default.
    @Published var costCapEnabled = false {
        didSet { defaults.set(costCapEnabled, forKey: CostCapKey.enabled) }
    }

    /// Dollars per session, as Claude Code estimates them (`cost.total_cost_usd`).
    @Published var costCapUSD = Settings.defaultCostCap {
        didSet { defaults.set(costCapUSD, forKey: CostCapKey.amount) }
    }

    private func loadCostCap() {
        costCapEnabled = defaults.bool(forKey: CostCapKey.enabled)
        costCapUSD = defaults.object(forKey: CostCapKey.amount) as? Double ?? Self.defaultCostCap
    }
}
