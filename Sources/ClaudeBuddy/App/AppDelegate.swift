import AppKit
import Combine

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settings = Settings()
    private let store = SessionStore()
    private let notices = NoticeCenter()
    /// Permission prompts answered from the buddy (see Approvals.swift).
    private let approvals = ApprovalCenter()
    private var approvalCard: ApprovalController!
    private let panel = BuddyPanel()
    private var content: BuddyContentView!
    private var sessionList: SessionListController!
    private var menu: MenuController!
    private var server: HookServer?
    private var alerts: Alerts!
    private var staleTimer: Timer?
    private let updates = UpdateChecker()
    private var setup: SetupWindowController!
    private var settingsWindow: SettingsWindowController?
    private var dragging = false
    private var subscriptions = Set<AnyCancellable>()
    private var hotKey: HotKey!
    /// Keep awake, low battery, heat, offline and calls (see `MacConditions`).
    private lazy var conditions = MacConditions(store: store, settings: settings)
    /// Another app already has the jump hotkey.
    private var hotKeyTaken = false {
        didSet { settingsWindow?.refresh() }
    }
    private var hiddenForFullScreen = false
    private var frontRecheck: DispatchWorkItem?
    /// Shown at the top of the menu when the hook server isn't listening.
    private(set) var serverProblem: String? {
        didSet { settingsWindow?.refresh() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // One buddy at a time: a second copy would only fight over the port.
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0 != NSRunningApplication.current }
        if !others.isEmpty {
            NSLog("Claude Buddy is already running; quitting this copy")
            NSApp.terminate(nil)
            return
        }

        // Before anything subscribes to the store, so restoring doesn't count as a change.
        store.restore(SessionArchive.load())
        store.$sessions.dropFirst()
            .debounce(for: .seconds(1), scheduler: DispatchQueue.main)
            .sink { sessions in SessionArchive.save(Array(sessions.values)) }
            .store(in: &subscriptions)

        // The buddy follows the top session's project (~/.claude-buddy/buddies.json).
        settings.showBuddy(forCwd: store.top?.cwd)
        store.$sessions.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.settings.showBuddy(forCwd: self?.store.top?.cwd) }
            .store(in: &subscriptions)

        // Sounds, notifications and reminders (clicking a notification is like clicking the buddy).
        alerts = Alerts(store: store, settings: settings)
        alerts.notifications.onClick = { [weak self] id in self?.activate(id) }
        alerts.onNotificationsDenied = { [weak self] in
            self?.notices.show("Notifications are off", "Allow in System Settings › Notifications", seconds: 6)
        }

        content = BuddyContentView(store: store, settings: settings, notices: notices, conditions: conditions, actions: BuddyActions(
            activate: { [weak self] id in self?.activate(id) },
            dragChanged: { [weak self] in
                self?.dragging = true
                self?.sessionList.hide()
                self?.panel.dragChanged()
            },
            dragEnded: { [weak self] in
                self?.dragging = false
                self?.panel.dragEnded()
            }
        ))
        panel.contentView = content
        // The saved origin is the buddy column's, so widening the window for the minis left the buddy put.
        // Dragging it out of a corner means you want it where you put it.
        panel.onMoved = { [weak self] origin in
            self?.settings.windowOrigin = NSPoint(x: origin.x + BuddyLayout.minisRoom, y: origin.y)
            self?.settings.placement = .free
        }
        placePanel()

        sessionList = SessionListController(store: store) { [weak self] id in
            self?.sessionList.hide()
            self?.activate(id)
        }
        approvals.isEnabled = { [weak self] in self?.settings.approvalsEnabled ?? false }
        approvals.onAnswered = { [weak self] session, _ in self?.store.permissionAnswered(session: session) }
        approvalCard = ApprovalController(center: approvals, store: store)
        approvalCard.anchorFrame = { [weak self] in self?.panel.frame ?? .zero }
        approvalCard.canShow = { [weak self] in
            guard let self else { return false }
            return self.settings.buddyVisible && !self.hiddenForFullScreen
        }
        // The card stays above the buddy as it moves.
        Publishers.Merge(NotificationCenter.default.publisher(for: NSWindow.didMoveNotification, object: panel),
                         NotificationCenter.default.publisher(for: NSWindow.didResizeNotification, object: panel))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.approvalCard.update() }
            .store(in: &subscriptions)
        // Turned off with cards open: they go back to the terminal.
        settings.$approvalsEnabled.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] enabled in if !enabled { self?.approvals.settleAll() } }
            .store(in: &subscriptions)
        sessionList.anchorFrame = { [weak self] in self?.content.mochiScreenFrame ?? .zero }
        sessionList.canShow = { [weak self] in
            guard let self else { return false }
            return !self.dragging && self.settings.buddyVisible && !self.hiddenForFullScreen
        }
        content.onHoverChanged = { [weak self] inside in self?.sessionList.buddyHover(inside) }

        menu = MenuController(store: store, settings: settings, actions: .init(
            activate: { [weak self] id in self?.activate(id) },
            setBuddyVisible: { [weak self] visible in self?.settings.buddyVisible = visible },
            notify: { [weak self] title, subtitle in self?.notices.show(title, subtitle) },
            serverProblem: { [weak self] in self?.serverProblem },
            useFreePort: { [weak self] in self?.useFreePort() },
            hotKeyTaken: { [weak self] in self?.hotKeyTaken ?? false },
            showSetup: { [weak self] in self?.setup.show() },
            showSettings: { [weak self] in self?.settingsWindow?.show() },
            quietReason: { [weak self] in self?.conditions.quietReason }
        ), updates: updates)
        content.menuProvider = { [weak self] in
            self?.sessionList.hide()
            return self?.menu.makeMenu()
        }

        // Settings take effect live. @Published fires before the value is stored, so hop to the next turn.
        settings.$size.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applySize() }
            .store(in: &subscriptions)
        settings.$buddyVisible.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyVisibility() }
            .store(in: &subscriptions)

        // Window and input: placement, hiding in full screen, ghost mode and the jump hotkey.
        // These react to notifications (app switches, Spaces, displays), never to a timer.
        Publishers.Merge3(settings.$placement.map { _ in }, settings.$followActiveScreen.map { _ in },
                          settings.$hideInFullScreen.map { _ in })
            .dropFirst(3).receive(on: DispatchQueue.main)
            .sink { [weak self] in
                self?.placePanel()
                self?.frontChanged()
            }
            .store(in: &subscriptions)
        Publishers.Merge3(store.$sessions.map { _ in }, settings.$ghostMode.map { _ in }, settings.$idleOpacity.map { _ in })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.applyGhost() }
            .store(in: &subscriptions)

        // The Mac around the sessions: a call quiets the sounds and fades the buddy (without touching
        // the mute and ghost settings); the low-battery warning uses the same notifications.
        alerts.isQuiet = { [weak self] in self?.conditions.quiet ?? false }
        alerts.failsOffline = { [weak self] in self?.conditions.failsOffline ?? false }
        conditions.notifications = alerts.notifications
        conditions.$quiet.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyGhost() }
            .store(in: &subscriptions)
        conditions.start()
        let workspace = NSWorkspace.shared.notificationCenter
        Publishers.Merge(workspace.publisher(for: NSWorkspace.didActivateApplicationNotification),
                         workspace.publisher(for: NSWorkspace.activeSpaceDidChangeNotification))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.frontChanged() }
            .store(in: &subscriptions)
        // A display was unplugged or rearranged: bring the buddy back onto a screen.
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.placePanel()
                self?.frontChanged()
            }
            .store(in: &subscriptions)
        hotKey = HotKey { [weak self] in self?.jumpToTop() }
        settings.$hotKey.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyHotKey() }
            .store(in: &subscriptions)
        updateFullScreen()

        startServer()
        // The CI status of the sessions' branches, when turned on in Settings (off by default).
        CIMonitor.shared.watch(store)

        // Push the state to GET /events clients when the sessions or the buddy change. The server
        // drops a state identical to the last one, so only visible changes go out.
        store.$sessions.map { _ in () }
            .merge(with: settings.$shownCharacter.map { _ in () }, store.$rateLimits.map { _ in () })
            .debounce(for: .milliseconds(250), scheduler: DispatchQueue.main)
            .sink { [weak self] in
                guard let self else { return }
                self.server?.publish(self.stateJSON())
            }
            .store(in: &subscriptions)

        // A usage window nearly used up: say so before Claude Code stops, once per window and period.
        store.$rateLimits.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] limits in self?.warnAboutRateLimits(limits) }
            .store(in: &subscriptions)

        setup = SetupWindowController(port: { [weak self] in self?.settings.port ?? Settings.defaultPort },
                                      serverProblem: { [weak self] in self?.serverProblem })
        settingsWindow = SettingsWindowController(settings: settings, updates: updates, actions: .init(
            port: { [weak self] in self?.settings.port ?? Settings.defaultPort },
            serverProblem: { [weak self] in self?.serverProblem },
            hotKeyTaken: { [weak self] in self?.hotKeyTaken ?? false },
            listen: { [weak self] port in self?.listen(on: port) },
            useFreePort: { [weak self] in self?.useFreePort() },
            notify: { [weak self] title, subtitle in self?.notices.show(title, subtitle) },
            showSetup: { [weak self] in self?.setup.show() }
        ))
        // After the server has had a moment to start, so its check doesn't race it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.setup.showOnFirstLaunch() }

        staleTimer = Timer.scheduledTimer(withTimeInterval: 10 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.store.removeStale() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        approvals.settleAll()
        server?.stop()
        conditions.stop()
        // Don't lose the last second of changes to the debounce.
        SessionArchive.save(Array(store.sessions.values))
    }

    /// (Re)starts the hook server on the configured port. Failures show up as a ⚠︎ line in the menu.
    private func startServer() {
        server?.stop()
        server = nil
        serverProblem = nil
        let server = HookServer(port: settings.port, handlers: .init(
            event: { [weak self] event in
                self?.store.apply(event)
                self?.approvals.eventArrived(event)
            },
            sessions: { [weak self] in self?.store.summaryJSON() ?? Data("{}".utf8) },
            state: { [weak self] in self?.stateJSON() ?? Data("{}".utf8) },
            failure: { [weak self] message in self?.serverProblem = message },
            status: { [weak self] update in self?.store.applyStatus(update) },
            approve: { [weak self] request, reply in
                // With no buddy on screen to show the card, the terminal decides.
                guard let self, self.approvalCard.canShow() else { return reply.send(nil) }
                self.approvals.request(request, reply: reply)
            }
        ))
        do {
            try server.start()
            self.server = server
        } catch {
            serverProblem = "Could not start server: \(error)"
            NSLog("Claude Buddy: \(serverProblem!)")
        }
    }

    private var rateLimitWarnings = RateLimitWarnings()

    /// A bubble over the buddy, and a notification when "Notify When It Needs You" is on. No sound: it's a
    /// heads-up, not a request.
    private func warnAboutRateLimits(_ limits: RateLimits) {
        let now = Date()
        for warning in rateLimitWarnings.check(limits, now: now) {
            let detail = warning.resetsAt.map { "Resets \(RateLimits.clock($0, now: now))" } ?? "Claude Code will pause when it runs out"
            notices.show(warning.title, detail, seconds: 8)
            if settings.notifyAttention {
                alerts.notifications.post(session: "rate-limit-\(warning.window.rawValue)", title: warning.title,
                                          subtitle: "Claude Code usage", body: detail)
            }
        }
    }

    /// For GET /state and GET /events.
    private func stateJSON() -> Data {
        store.stateJSON(buddy: settings.shownCharacter.displayName)
    }

    /// The port is taken: pick a free one and listen there.
    private func useFreePort() {
        guard let port = HookServer.freePort() else {
            notices.show("No free port found", "Try again, or relaunch")
            return
        }
        listen(on: port)
    }

    /// Saves `port` to ~/.claude-buddy/port and restarts the server on it (Switch to a Free Port, and
    /// the port in Settings). The hook reads that file on every run, so the next event already goes there.
    private func listen(on port: UInt16) {
        do {
            try Settings.savePort(port)
        } catch {
            NSLog("Claude Buddy: saving the port failed: \(error)")
            notices.show("Couldn't save the port", "~/.claude-buddy/port")
            return
        }
        startServer()
        if serverProblem == nil {
            notices.show("Listening on port \(port)", "Hooks will use it from now on")
        } else {
            notices.show("Port \(port) didn't work", "See the menu", seconds: 6)
        }
    }

    /// Clicked a session: mark it seen, then switch its terminal to its tab (or just bring the app forward).
    private func activate(_ id: String) {
        guard let session = store.sessions[id] else { return }
        store.acknowledge(id)
        guard let terminal = session.terminal else {
            notices.show("No terminal to switch to", session.project)
            return
        }
        // Let the calmer state render before the (brief, main-thread) AppleScript runs.
        DispatchQueue.main.async { [weak self] in
            Task { @MainActor [weak self] in
                let (result, app) = await TerminalFocus.focus(terminal)
                guard let self else { return }
                let name = app?.name ?? "the terminal"
                switch result {
                case .focused, .activated:
                    break
                case .tabClosed:
                    self.notices.show("That tab is closed", session.project)
                case .notRunning:
                    self.notices.show("\(name) isn't running", session.project)
                case .notAuthorized:
                    self.notices.show("Can't control \(name)", "Allow in Privacy › Automation", seconds: 6)
                case .unknownTerminal:
                    self.notices.show("Unknown terminal", session.project)
                case .failed(let message):
                    NSLog("Claude Buddy: focusing \(name) failed: \(message)")
                    self.notices.show("Couldn't switch tabs", session.project)
                }
            }
        }
    }

    private func applySize() {
        // Keep the bottom-left corner put, so Mochi stays planted where it was.
        var frame = panel.frame
        frame.size = BuddyLayout.windowSize(height: settings.size.height)
        panel.setFrame(frame, display: true)
        if settings.placement != .free { placePanel() }
        content.layoutParts()
    }

    private func applyVisibility() {
        if settings.buddyVisible && !hiddenForFullScreen {
            panel.orderFrontRegardless()
        } else {
            sessionList.hide()
            panel.orderOut(nil)
        }
        approvalCard?.update()
    }

    private func placePanel() {
        let size = BuddyLayout.windowSize(height: settings.size.height)
        if settings.placement != .free, let screen = cornerScreen() {
            panel.setFrame(PlacementMath.cornerFrame(settings.placement, size: size, visible: screen.visibleFrame), display: true)
            return
        }
        // The saved origin is kept as it is, so the buddy goes back when its display does.
        var column = NSRect(origin: settings.windowOrigin ?? defaultOrigin(for: size),
                            size: NSSize(width: BuddyLayout.width, height: size.height))
        column = PlacementMath.rescued(column, headroom: BuddyLayout.bubbleArea,
                                       screens: NSScreen.screens.map { ($0.frame, $0.visibleFrame) })
        panel.setFrame(NSRect(origin: NSPoint(x: column.minX - BuddyLayout.minisRoom, y: column.minY), size: size), display: true)
    }

    /// Bottom right of the main screen, for the buddy's column.
    private func defaultOrigin(for size: NSSize) -> NSPoint {
        let visible = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        let frame = PlacementMath.cornerFrame(.bottomRight, size: size, visible: visible)
        return NSPoint(x: frame.minX + BuddyLayout.minisRoom, y: frame.minY)
    }

    /// The screen whose corner the buddy sits in: the main one, or with Follow the Active Screen, the
    /// one with the frontmost app's front window (or else the pointer).
    private func cornerScreen() -> NSScreen? {
        let screens = NSScreen.screens
        guard settings.followActiveScreen else { return NSScreen.main ?? screens.first }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let target = WindowList.onScreen().first { $0.pid == front }?.frame
            ?? NSRect(origin: NSEvent.mouseLocation, size: NSSize(width: 1, height: 1))
        return PlacementMath.screenIndex(for: target, in: screens.map(\.frame)).map { screens[$0] }
            ?? NSScreen.main ?? screens.first
    }

    /// Another app came forward, the Space changed, or the displays did: follow the active screen
    /// and re-check full screen. Window lists lag behind a Space switch, so check once more after it.
    private func frontChanged() {
        followActiveScreen()
        updateFullScreen()
        frontRecheck?.cancel()
        let recheck = DispatchWorkItem { [weak self] in
            self?.followActiveScreen()
            self?.updateFullScreen()
        }
        frontRecheck = recheck
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: recheck)
    }

    private func followActiveScreen() {
        guard settings.placement != .free, settings.followActiveScreen, !dragging else { return }
        placePanel()
    }

    /// With Hide in Full Screen, the buddy steps aside while a full-screen window covers its screen.
    private func updateFullScreen() {
        var covered = false
        if settings.hideInFullScreen, !dragging {
            let screens = NSScreen.screens
            if let index = PlacementMath.screenIndex(for: panel.frame, in: screens.map(\.frame)) {
                // Full-screen windows stop below the notch, on displays that have one.
                var area = screens[index].frame
                area.size.height -= screens[index].safeAreaInsets.top
                covered = PlacementMath.isCovered(area, by: WindowList.onScreen().map(\.frame))
            }
        }
        guard covered != hiddenForFullScreen else { return }
        hiddenForFullScreen = covered
        applyVisibility()
    }

    /// Ghost mode: while nothing needs you, the buddy fades and clicks go through it to what's below
    /// (so hovering doesn't show the list then). Done, Needs you and errors bring it back.
    /// A call (with Quiet During Calls) does the same, ghost mode or not.
    private func applyGhost() {
        let waiting = store.top?.state.isWaiting ?? false
        let ghost = (settings.ghostMode || conditions.quiet) && !waiting
        if ghost != panel.ignoresMouseEvents {
            var reasons: [String] = []
            if settings.ghostMode { reasons.append("Ghost Mode on") }
            if conditions.quiet { reasons.append("call: \(conditions.quietReason ?? "unknown")") }
            if waiting { reasons.append("a session needs you") }
            let why = reasons.isEmpty ? "nothing" : reasons.joined(separator: "; ")
            Log.look.info("ghost \(ghost ? "on" : "off", privacy: .public) (\(why, privacy: .public)); top: \(self.store.top.map { "\($0.state)" } ?? "none", privacy: .public)")
        }
        panel.ignoresMouseEvents = ghost
        if ghost { sessionList.hide() }
        let alpha = ghost ? settings.idleOpacity : 1
        guard panel.alphaValue != alpha else { return }
        Log.look.info("opacity \(self.panel.alphaValue, format: .fixed(precision: 2), privacy: .public) -> \(alpha, format: .fixed(precision: 2), privacy: .public), click-through \(ghost, privacy: .public)")
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            panel.animator().alphaValue = alpha
        }
    }

    private func applyHotKey() {
        hotKeyTaken = !hotKey.set(settings.hotKey)
        if hotKeyTaken {
            notices.show("\(settings.hotKey.label) is taken", "Pick another under Jump Hotkey", seconds: 6)
        }
    }

    /// The jump hotkey: switch to the most urgent session, as if you'd clicked the buddy.
    private func jumpToTop() {
        guard let top = store.top else {
            notices.show("No sessions", "Nothing to jump to")
            return
        }
        activate(top.id)
    }
}
