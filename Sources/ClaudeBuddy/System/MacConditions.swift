import AppKit
import Combine

/// Watches the MacBook around the sessions: keeps it awake while a session works, warns about a low
/// battery, notices heat, a lost network and calls, and decides which prop the buddy shows
/// (`MacConditionRules`). Everything reacts to notifications from macOS (power sources, thermal
/// state, network path, Core Audio and CoreMediaIO listeners) and to session changes; the only timer
/// is a one-shot for when a working session goes quiet for too long.
@MainActor
final class MacConditions: ObservableObject {
    /// The prop to show beside the buddy, if any.
    @Published private(set) var shown: MacCondition?
    /// On a call with Quiet During Calls on: no sounds, and the buddy fades like in ghost mode.
    @Published private(set) var quiet = false
    /// Sessions whose error happened while offline; their Oops! bubble says so.
    @Published private(set) var offlineErrors: Set<String> = []

    private(set) var workingCount = 0
    private(set) var onCall = false
    var keepingAwake: Bool { keepAwake.isHeld }

    /// For the low-battery notification (set to `Alerts`' notifications).
    var notifications: Notifications?

    private let store: SessionStore
    private let settings: Settings
    private let keepAwake = KeepAwake()
    private let battery = BatteryMonitor()
    private let network = NetworkMonitor()
    private let calls = CallMonitor()
    private var thermal = ProcessInfo.processInfo.thermalState
    /// When the network last came back (for `MacConditionRules.offlineGrace`).
    private var onlineSince: Date?
    private var errored: Set<String> = []
    private var batteryWarning = BatteryWarning()
    private var quietTimer: Timer?
    private var subscriptions = Set<AnyCancellable>()

    static let batteryNotification = "low-battery"

    init(store: SessionStore, settings: Settings) {
        self.store = store
        self.settings = settings
    }

    func start() {
        battery.onChange = { [weak self] _ in self?.update() }
        battery.start()
        network.onChange = { [weak self] online in
            if online { self?.onlineSince = Date() }
            self?.update()
        }
        network.start()
        calls.onChange = { [weak self] onCall in
            self?.onCall = onCall
            self?.update()
        }
        NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.thermal = ProcessInfo.processInfo.thermalState
                self?.update()
            }
            .store(in: &subscriptions)
        // @Published fires before the value is stored, so hop to the next turn.
        Publishers.MergeMany(store.$sessions.map { _ in }.eraseToAnyPublisher(),
                             settings.$keepAwakeWhileWorking.map { _ in }.eraseToAnyPublisher(),
                             settings.$lowBatteryWarning.map { _ in }.eraseToAnyPublisher(),
                             settings.$lowBatteryThreshold.map { _ in }.eraseToAnyPublisher(),
                             settings.$quietDuringCalls.map { _ in }.eraseToAnyPublisher())
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.update() }
            .store(in: &subscriptions)
    }

    /// Lets the Mac sleep again (on quit; macOS would drop the assertion with the process anyway).
    func stop() {
        quietTimer?.invalidate()
        keepAwake.set(false)
    }

    /// Shown after "Oops!" for a session that failed while offline.
    func errorDetail(for session: String) -> String? {
        offlineErrors.contains(session) ? "offline" : nil
    }

    /// Why the buddy is quiet for a call, e.g. "Zoom is using the microphone"; nil when it isn't.
    /// Read when asked (the menu opening), so it names whoever is recording right then.
    var quietReason: String? {
        guard quiet else { return nil }
        return Self.describeCall(microphoneApps: calls.microphoneApps, cameraOn: calls.cameraOn)
    }

    static func describeCall(microphoneApps apps: [String], cameraOn: Bool) -> String {
        let microphone: String? = switch apps.count {
        case 0: nil
        case 1: "\(apps[0]) is using the microphone"
        case 2: "\(apps[0]) and \(apps[1]) are using the microphone"
        default: "\(apps.dropLast().joined(separator: ", ")) and \(apps[apps.count - 1]) are using the microphone"
        }
        switch (microphone, cameraOn) {
        case let (microphone?, true): return "\(microphone), and a camera is on"
        case let (microphone?, false): return microphone
        case (nil, true): return "A camera is on"
        // Between two bursts of recording: the next check ends the call.
        case (nil, false): return "The microphone was just in use"
        }
    }

    /// Whether an error happening now counts as failing offline.
    var failsOffline: Bool {
        MacConditionRules.failsOffline(online: network.isOnline, onlineSince: onlineSince, now: Date())
    }

    private func update() {
        let now = Date()
        let sessions = store.sessions
        workingCount = MacConditionRules.workingCount(sessions.values, now: now)
        keepAwake.set(MacConditionRules.holdsAwake(enabled: settings.keepAwakeWhileWorking, workingCount: workingCount))
        scheduleQuietCheck(now: now)

        // Errors that are new since the last look, and whether they happened offline.
        let errors = Set(sessions.values.filter { $0.state == .attention && $0.isError }.map(\.id))
        var offline = offlineErrors.intersection(errors)
        if failsOffline { offline.formUnion(errors.subtracting(errored)) }
        errored = errors
        if offline != offlineErrors { offlineErrors = offline }

        let threshold = settings.lowBatteryThreshold
        let wasWarned = batteryWarning.warned
        if batteryWarning.update(battery.status, threshold: threshold, workingCount: workingCount), settings.lowBatteryWarning {
            warnBattery()
        }
        // Plugged in: the warning is old news.
        if wasWarned && !batteryWarning.warned { notifications?.remove(session: Self.batteryNotification) }

        if settings.quietDuringCalls { calls.start() }
        let quiet = settings.quietDuringCalls && onCall
        if quiet != self.quiet { self.quiet = quiet }

        let shown = MacConditionRules.shown(.init(
            buddyState: store.top?.state ?? .idle, workingCount: workingCount, keepingAwake: keepAwake.isHeld,
            battery: battery.status, batteryWarning: settings.lowBatteryWarning, batteryThreshold: threshold,
            online: network.isOnline, thermal: thermal))
        if shown != self.shown { self.shown = shown }
    }

    /// One notification per discharge, if Notify When It Needs You is on.
    private func warnBattery() {
        guard settings.notifyAttention, let percent = battery.status?.percent else { return }
        let sessions = workingCount == 1 ? "1 session" : "\(workingCount) sessions"
        notifications?.post(session: Self.batteryNotification, title: "Battery at \(percent)%",
                            subtitle: "Claude Buddy", body: "Plug in — \(sessions) running")
    }

    /// Re-checks when the next working session would go quiet for too long, so a lost stop event
    /// can't keep the Mac awake for hours.
    private func scheduleQuietCheck(now: Date) {
        quietTimer?.invalidate()
        quietTimer = nil
        guard let next = MacConditionRules.nextQuietExpiry(store.sessions.values, now: now) else { return }
        let timer = Timer(fire: next.addingTimeInterval(1), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        timer.tolerance = 30
        RunLoop.main.add(timer, forMode: .common)
        quietTimer = timer
    }
}
