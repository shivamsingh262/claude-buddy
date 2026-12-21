import AppKit
import Combine
import SwiftUI

/// The menu bar icon and the menu it shares with right-clicking the buddy.
@MainActor
final class MenuController: NSObject, NSMenuDelegate {
    struct Actions {
        var activate: (String) -> Void
        var setBuddyVisible: (Bool) -> Void
        var notify: (String, String) -> Void
        var serverProblem: () -> String?
        /// Moves the server to a free port (and tells the hook), after the current one failed.
        var useFreePort: () -> Void
        /// Another app already has the jump hotkey.
        var hotKeyTaken: () -> Bool
        var showSetup: () -> Void
        var showSettings: () -> Void
        /// Why the buddy is faded for a call (which app has the microphone, or a camera), if it is.
        var quietReason: () -> String?
    }

    private let store: SessionStore
    private let settings: Settings
    private let actions: Actions
    private let updates: UpdateChecker
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var subscriptions = Set<AnyCancellable>()

    init(store: SessionStore, settings: Settings, actions: Actions, updates: UpdateChecker) {
        self.store = store
        self.settings = settings
        self.actions = actions
        self.updates = updates
        super.init()

        if let button = statusItem.button {
            button.image = BuddyIcons.icon(for: settings.shownCharacter)
            button.imagePosition = .imageLeading
            button.toolTip = "Claude Buddy"
        }
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        store.$sessions
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateBadge() }
            .store(in: &subscriptions)
        // The icon is the buddy on screen, which may be a project's buddy from buddies.json.
        settings.$shownCharacter
            .sink { [weak self] character in self?.statusItem.button?.image = BuddyIcons.icon(for: character) }
            .store(in: &subscriptions)
        // Render the picker's previews once launch has settled, so the first menu opens instantly.
        DispatchQueue.main.async { BuddyPreviews.warm() }
    }

    /// A fresh menu for right-clicking the buddy.
    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        populate(menu)
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        populate(menu)
    }

    private func updateBadge() {
        let waiting = store.waitingCount
        statusItem.button?.title = waiting > 0 ? " \(waiting)" : ""
    }

    private func populate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false

        if let problem = actions.serverProblem() {
            menu.addItem(disabled("⚠︎ \(problem). Hooks can't reach the buddy."))
            menu.addItem(ClosureMenuItem("Switch to a Free Port") { [actions] in actions.useFreePort() })
            menu.addItem(.separator())
        }
        if let reason = actions.quietReason() {
            let item = disabled("Quiet: \(reason)")
            item.toolTip = "The buddy fades and lets clicks through until the call ends. Turn this off under Mac → Quiet During Calls"
            menu.addItem(item)
            menu.addItem(.separator())
        }
        if let release = updates.available {
            menu.addItem(ClosureMenuItem("Update available: \(release.tag)") { NSWorkspace.shared.open(release.page) })
            menu.addItem(.separator())
        }

        let sessions = store.sortedSessions
        menu.addItem(disabled(sessions.isEmpty ? "No active sessions" : "Sessions"))
        let now = Date()
        let names = store.displayNames
        for session in sessions {
            let snoozed = session.snoozeLeft(now: now).map { " · snoozed \($0)" } ?? ""
            let title = "\(names[session.id] ?? session.baseName) — \(session.statusLine(now: now)) · \(session.changedAgo(now: now))\(snoozed)"
            let item = ClosureMenuItem(title) { [actions] in
                actions.activate(session.id)
            }
            item.image = Self.dot(NSColor(session.stateColor))
            item.toolTip = session.cwd
            menu.addItem(item)
        }
        if let usage = store.rateLimits.label(now: now) {
            let item = disabled("Usage · \(usage)")
            item.toolTip = store.rateLimits.details(now: now)
            menu.addItem(item)
        }
        if store.waitingCount > 0 {
            menu.addItem(ClosureMenuItem("Mark All as Seen") { [store] in store.acknowledgeAll() })
        }
        if !sessions.isEmpty {
            // Ticked sessions are snoozed: they don't drive the buddy, badge or sounds. Click to toggle.
            let snoozeItem = NSMenuItem(title: "Snooze for \(Int(SessionStore.snoozeLength / 60)) Minutes", action: nil, keyEquivalent: "")
            let snoozes = NSMenu()
            for session in sessions {
                let name = names[session.id] ?? session.baseName
                snoozes.addItem(ClosureMenuItem(name, checked: session.isSnoozed) { [store] in
                    session.isSnoozed ? store.unsnooze(session.id) : store.snooze(session.id)
                })
            }
            snoozeItem.submenu = snoozes
            menu.addItem(snoozeItem)
        }

        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(settings.buddyVisible ? "Hide Buddy" : "Show Buddy") { [settings, actions] in
            actions.setBuddyVisible(!settings.buddyVisible)
        })
        menu.addItem(ClosureMenuItem("Mute Sounds", checked: !settings.soundsEnabled) { [settings] in
            settings.soundsEnabled.toggle()
        })
        menu.addItem(AlertsMenu.item(settings: settings))
        menu.addItem(MacMenu.item(settings: settings))

        let buddyItem = NSMenuItem(title: "Buddy", action: nil, keyEquivalent: "")
        let buddies = NSMenu()
        let picker = NSMenuItem()
        picker.view = BuddyPickerView(selected: settings.defaultCharacter) { [settings, actions, store] character in
            settings.surpriseMe = false
            settings.character = character
            // buddies.json can keep another buddy on screen for this project; say so, or the pick looks ignored.
            let shown = settings.shownCharacter
            if shown != character, let project = store.top?.project {
                actions.notify("\(project) shows \(shown.displayName)", "Set in ~/.claude-buddy/buddies.json")
            }
        }
        buddies.addItem(picker)
        buddies.addItem(.separator())
        let surprise = ClosureMenuItem("Surprise Me", checked: settings.surpriseMe) { [settings] in
            settings.surpriseMe.toggle()
        }
        surprise.toolTip = "A random buddy each time Claude Buddy starts"
        buddies.addItem(surprise)
        buddyItem.submenu = buddies
        menu.addItem(buddyItem)

        let sizeItem = NSMenuItem(title: "Size", action: nil, keyEquivalent: "")
        let sizes = NSMenu()
        for size in Settings.Size.allCases {
            sizes.addItem(ClosureMenuItem(size.label, checked: settings.size == size) { [settings] in settings.size = size })
        }
        sizeItem.submenu = sizes
        menu.addItem(sizeItem)

        let positionItem = NSMenuItem(title: "Position", action: nil, keyEquivalent: "")
        let positions = NSMenu()
        positions.autoenablesItems = false
        for placement in Placement.allCases {
            positions.addItem(ClosureMenuItem(placement.label, checked: settings.placement == placement) { [settings] in
                settings.placement = placement
            })
            if placement == .free { positions.addItem(.separator()) }
        }
        positions.addItem(.separator())
        let follow = ClosureMenuItem("Follow the Active Screen", checked: settings.followActiveScreen) { [settings] in
            settings.followActiveScreen.toggle()
        }
        follow.isEnabled = settings.placement != .free
        follow.toolTip = "Move to the same corner of the screen you're working on"
        positions.addItem(follow)
        positions.addItem(ClosureMenuItem("Hide in Full Screen", checked: settings.hideInFullScreen) { [settings] in
            settings.hideInFullScreen.toggle()
        })
        positionItem.submenu = positions
        menu.addItem(positionItem)

        let ghostItem = NSMenuItem(title: "Ghost Mode", action: nil, keyEquivalent: "")
        let ghost = NSMenu()
        ghost.autoenablesItems = false
        let fade = ClosureMenuItem("Fade and Click Through When Idle", checked: settings.ghostMode) { [settings] in
            settings.ghostMode.toggle()
        }
        fade.toolTip = "Until a session is done or needs you. Hovering won't show the list then"
        ghost.addItem(fade)
        ghost.addItem(.separator())
        ghost.addItem(disabled("Opacity When Idle"))
        for opacity in Settings.idleOpacities {
            ghost.addItem(ClosureMenuItem("\(Int(opacity * 100))%", checked: settings.idleOpacity == opacity) { [settings] in
                settings.idleOpacity = opacity
            })
        }
        ghostItem.submenu = ghost
        menu.addItem(ghostItem)

        let hotKeyItem = NSMenuItem(title: "Jump Hotkey", action: nil, keyEquivalent: "")
        let hotKeys = NSMenu()
        hotKeys.autoenablesItems = false
        hotKeys.addItem(disabled("Jump to the most urgent session"))
        if actions.hotKeyTaken() {
            hotKeys.addItem(disabled("⚠︎ \(settings.hotKey.label) is taken by another app"))
        }
        hotKeys.addItem(.separator())
        for preset in Settings.HotKeyPreset.allCases {
            hotKeys.addItem(ClosureMenuItem(preset.label, checked: settings.hotKey == preset) { [settings] in
                settings.hotKey = preset
            })
        }
        hotKeyItem.submenu = hotKeys
        menu.addItem(hotKeyItem)

        menu.addItem(ClosureMenuItem("Launch at Login", checked: LoginItem.isEnabled) { [actions] in
            if let notice = LoginItem.change(to: !LoginItem.isEnabled) { actions.notify(notice.title, notice.subtitle) }
        })

        menu.addItem(.separator())
        let settingsItem = ClosureMenuItem("Settings…") { [actions] in actions.showSettings() }
        settingsItem.keyEquivalent = ","
        menu.addItem(settingsItem)
        menu.addItem(ClosureMenuItem("Setup & Health…") { [actions] in actions.showSetup() })
        if UpdateChecker.repository != nil {
            menu.addItem(ClosureMenuItem("Check for Updates Automatically", checked: updates.automatic) { [updates] in
                updates.automatic.toggle()
            })
            menu.addItem(ClosureMenuItem("Check for Updates…") { [updates, actions] in
                Task {
                    do {
                        let (latest, isNewer) = try await updates.check()
                        actions.notify(isNewer ? "Update available: \(latest.tag)" : "You're up to date",
                                       isNewer ? "Open the menu to get it" : "Claude Buddy \(UpdateChecker.currentVersion)")
                    } catch {
                        NSLog("Claude Buddy: update check failed: \(error)")
                        actions.notify("Couldn't check for updates", "Try again later")
                    }
                }
            })
        }

        menu.addItem(.separator())
        let quit = ClosureMenuItem("Quit Claude Buddy") { NSApp.terminate(nil) }
        quit.keyEquivalent = "q"
        menu.addItem(quit)
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private static func dot(_ color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 10, height: 10), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
    }
}

/// NSMenuItem that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, checked: Bool = false, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        state = checked ? .on : .off
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func fire() { handler() }
}
