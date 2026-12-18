import AppKit
import Combine
import SwiftUI

// MARK: - Presentation shared by the list and the menus

extension SessionStore.Session {
    var stateLabel: String {
        switch state {
        case .attention: isError ? "Hit an error" : "Needs you"
        case .finished: "Done"
        case .working: "Working"
        case .idle: "Idle"
        }
    }

    var stateColor: Color {
        switch state {
        case .attention: MochiPalette.alert
        case .finished: Color(red: 0.30, green: 0.72, blue: 0.42)
        case .working: Color(red: 0.36, green: 0.60, blue: 0.96)
        case .idle: Color(white: 0.6)
        }
    }

    /// The state with what it's about: "Needs you · Claude needs your permission to use Bash",
    /// "Working · 12m", "Compacting…", and how many subagents run in the background: "Done · 2 in background".
    func statusLine(now: Date = Date()) -> String {
        if job != nil { return jobStatusLine(now: now) }
        let line = baseStatusLine(now: now)
        return backgroundCount > 0 ? "\(line) · \(backgroundCount) in background" : line
    }

    private func baseStatusLine(now: Date) -> String {
        if isCompacting { return "Compacting…" }
        if let limitLine { return limitLine }
        switch state {
        case .attention where !isError:
            if let detail = waitingMessage ?? toolLabel { return "\(stateLabel) · \(detail)" }
        case .working:
            if let tool = longTool(now: now) { return "Running \(tool.name) · \(Self.duration(tool.elapsed))" }
            if let elapsed = workingFor(now: now) { return "\(stateLabel) · \(Self.duration(elapsed))" }
        default:
            break
        }
        return stateLabel
    }

    /// Minutes left on a snooze: "24m"; nil when not snoozed.
    func snoozeLeft(now: Date = Date()) -> String? {
        snoozedUntil.map { Self.duration(max(60, $0.timeIntervalSince(now))) }
    }

    /// "<1m", "12m", "1h 05m".
    static func duration(_ seconds: TimeInterval) -> String {
        switch seconds {
        case ..<60: return "<1m"
        case ..<3600: return "\(Int(seconds / 60))m"
        default: return "\(Int(seconds / 3600))h \(String(format: "%02d", Int(seconds / 60) % 60))m"
        }
    }

    /// "now", "4m ago", "2h ago", "3d ago".
    func changedAgo(now: Date = Date()) -> String {
        let seconds = max(0, now.timeIntervalSince(changedAt))
        switch seconds {
        case ..<60: return "now"
        case ..<3600: return "\(Int(seconds / 60))m ago"
        case ..<86400: return "\(Int(seconds / 3600))h ago"
        default: return "\(Int(seconds / 86400))d ago"
        }
    }
}

extension SessionStore {
    /// Most urgent first, then most recently changed; snoozed sessions last.
    var sortedSessions: [Session] {
        sessions.values.sorted {
            if $0.isSnoozed != $1.isSnoozed { return !$0.isSnoozed }
            return ($0.state, $0.changedAt) > ($1.state, $1.changedAt)
        }
    }
}

// MARK: - SwiftUI list

enum SessionListLayout {
    static let width: CGFloat = 250
    static let header: CGFloat = 28
    static let row: CGFloat = 38
    static let more: CGFloat = 20
    static let bottomPadding: CGFloat = 6
    static let maxRows = 8

    static func height(sessionCount: Int) -> CGFloat {
        let rows = max(1, min(sessionCount, maxRows))
        return header + CGFloat(rows) * row + (sessionCount > maxRows ? more : 0) + bottomPadding
    }
}

struct SessionListView: View {
    @ObservedObject var store: SessionStore
    var onSelect: (String) -> Void

    var body: some View {
        let sessions = store.sortedSessions
        let names = store.displayNames
        TimelineView(.periodic(from: .now, by: 30)) { context in
            VStack(alignment: .leading, spacing: 0) {
                header(sessions.isEmpty ? "Claude Code sessions" : "Claude Code sessions · \(sessions.count)", now: context.date)
                if sessions.isEmpty {
                    Text("No active sessions")
                        .font(.system(size: 12.5, design: .rounded))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .frame(height: SessionListLayout.row)
                } else {
                    ForEach(sessions.prefix(SessionListLayout.maxRows)) { session in
                        SessionRow(session: session, name: names[session.id] ?? session.baseName, now: context.date,
                                   onTap: { onSelect(session.id) },
                                   onSnooze: { session.isSnoozed ? store.unsnooze(session.id) : store.snooze(session.id) })
                    }
                    if sessions.count > SessionListLayout.maxRows {
                        Text("+\(sessions.count - SessionListLayout.maxRows) more in the menu bar")
                            .font(.system(size: 11, design: .rounded))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 12)
                            .frame(height: SessionListLayout.more)
                    }
                }
            }
            .padding(.bottom, SessionListLayout.bottomPadding)
            .frame(width: SessionListLayout.width, alignment: .topLeading)
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.1)))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

extension SessionListView {
    /// The title, and at its right the account's usage ("5h 72% · 7d 31%") once the status line bridge has
    /// reported it. The title keeps its room: the usage gives up the weekly share first, then everything.
    @ViewBuilder
    fileprivate func header(_ title: String, now: Date) -> some View {
        let limits = store.rateLimits
        let tint = limits.tint(now: now)
        let details = limits.details(now: now)
        ViewThatFits(in: .horizontal) {
            headerRow(title, usage: limits.label(now: now).map { RateLimitLabel(text: $0, tint: tint, details: details) })
            headerRow(title, usage: (limits.label(now: now, windows: [.fiveHour]) ?? limits.label(now: now))
                .map { RateLimitLabel(text: $0, tint: tint, details: details) })
            headerRow(title, usage: nil as RateLimitLabel?)
        }
        .padding(.horizontal, 12)
        .frame(height: SessionListLayout.header, alignment: .bottom)
    }

    private func headerRow(_ title: String, usage: RateLimitLabel?) -> some View {
        HStack(alignment: .lastTextBaseline, spacing: 6) {
            Text(title)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
            Spacer(minLength: 4)
            if let usage { usage }
        }
    }
}

private struct SessionRow: View {
    let session: SessionStore.Session
    let name: String
    let now: Date
    let onTap: () -> Void
    let onSnooze: () -> Void
    @State private var hovered = false
    // The cost cap, straight from the preferences Settings keeps (see SessionUsage.swift).
    @AppStorage(Settings.CostCapKey.enabled) private var costCapEnabled = false
    @AppStorage(Settings.CostCapKey.amount) private var costCapUSD = Settings.defaultCostCap

    var body: some View {
        HStack(spacing: 9) {
            Circle().fill(session.stateColor).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 0) {
                Text(name)
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .truncationMode(.middle)
                // The status says what's going on, so when the row is crowded the extras give way
                // rather than the status being cut short: first the todo bar, and context and cost
                // unless they're worth flagging; then those altogether.
                ViewThatFits(in: .horizontal) {
                    detail(.full)
                    detail(.compact)
                    detail(.minimal)
                }
            }
            .help(session.waitingMessage ?? session.cwd)
            .layoutPriority(1)   // all the room the time (fixed below) leaves, not half of it
            Spacer(minLength: 6)
            if hovered {
                Button(action: onSnooze) {
                    Image(systemName: session.isSnoozed ? "bell" : "moon.zzz")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(session.isSnoozed ? "Unsnooze" : "Snooze for \(Int(SessionStore.snoozeLength / 60)) minutes")
            } else if let left = session.snoozeLeft(now: now) {
                Label(left, systemImage: "moon.zzz")
                    .labelStyle(SnoozeLabelStyle())
                    .font(.system(size: 11, design: .rounded).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
            } else {
                Text(session.changedAgo(now: now))
                    .font(.system(size: 11, design: .rounded).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
        .opacity(session.isSnoozed ? 0.55 : 1)
        .padding(.horizontal, 8)
        .frame(height: SessionListLayout.row - 2)
        .background(RoundedRectangle(cornerRadius: 7).fill(hovered ? Color.primary.opacity(0.08) : .clear))
        .background(RoundedRectangle(cornerRadius: 7).fill(
            session.isOverCostCap(Settings.costCap(enabled: costCapEnabled, amount: costCapUSD)) ? Color.orange.opacity(0.14) : .clear))
        .contentShape(Rectangle())
        .padding(.horizontal, 4)
        .padding(.vertical, 1)
        .onHover { hovered = $0 }
        .onTapGesture(perform: onTap)
        .contextMenu {
            Button(session.isSnoozed ? "Unsnooze" : "Snooze for \(Int(SessionStore.snoozeLength / 60)) Minutes", action: onSnooze)
        }
    }

    private enum Detail { case full, compact, minimal }

    /// The line under the name: the status, then whatever extras `level` leaves room for.
    private func detail(_ level: Detail) -> some View {
        let costCap = Settings.costCap(enabled: costCapEnabled, amount: costCapUSD)
        // Compact keeps only the numbers worth flagging: a nearly full context, a cost past the cap.
        var usage = session
        if level != .full {
            if !session.isContextFull || level == .minimal { usage.contextPercent = nil }
            if !session.isOverCostCap(costCap) || level == .minimal { usage.costUSD = nil }
        }
        let showsUsage = usage.usageLabel != nil
        return HStack(spacing: 4) {
            if session.job != nil { JobTag() }
            Text(session.statusLine(now: now))
                .font(.system(size: 11, design: .rounded))
                .foregroundStyle(session.state == .attention ? session.stateColor : .secondary)
                .lineLimit(1)
            if session.isLongRunning(now: now) {
                // A subtle hint that this turn has been going for a while.
                Image(systemName: "hourglass")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.orange)
                    .help("Working for over \(Int(SessionStore.longRunningAfter / 60)) minutes")
            } else if session.isToolLongRunning(now: now) {
                Image(systemName: "hourglass")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.orange)
                    .help("A tool has been running for over \(Int(SessionStore.veryLongToolAfter / 60)) minutes")
            }
            if let todo = session.todo, level != .minimal {
                TodoProgressView(progress: todo, active: level == .full && session.state == .working)
            }
            if showsUsage {
                Text("·").font(.system(size: 11, design: .rounded)).foregroundStyle(.secondary)
                UsageLabel(session: usage, costCap: costCap)
            }
            CIBadge(session: session)   // the branch's latest CI run, when that's turned on
        }
    }
}

/// Icon and text close together: "☾ 24m".
private struct SnoozeLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 2) {
            configuration.icon
            configuration.title
        }
    }
}

// MARK: - Panel + hover logic

/// Shows the session list beside Mochi while the pointer rests on Mochi or on the list.
@MainActor
final class SessionListController {
    private static let showDelay: TimeInterval = 0.35
    private static let hideDelay: TimeInterval = 0.3

    private let store: SessionStore
    private let panel = BuddyPanel()
    private var buddyHovered = false
    private var listHovered = false
    private var pending: DispatchWorkItem?
    private var subscription: AnyCancellable?

    /// Mochi's frame in screen coordinates.
    var anchorFrame: () -> NSRect = { .zero }
    /// False while dragging or while the buddy is hidden.
    var canShow: () -> Bool = { true }

    init(store: SessionStore, onSelect: @escaping (String) -> Void) {
        self.store = store
        panel.hasShadow = true
        let host = FirstMouseHostingView(rootView: SessionListView(store: store, onSelect: onSelect))
        host.sizingOptions = []
        let tracker = HoverTrackingView()
        tracker.addSubview(host)
        host.autoresizingMask = [.width, .height]
        tracker.onHover = { [weak self] inside in
            self?.listHovered = inside
            self?.update()
        }
        panel.contentView = tracker

        subscription = store.$sessions
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.panel.isVisible else { return }
                self.place()
            }
    }

    func buddyHover(_ inside: Bool) {
        buddyHovered = inside
        update()
    }

    func hide() {
        pending?.cancel()
        buddyHovered = false
        listHovered = false
        panel.orderOut(nil)
    }

    private func update() {
        pending?.cancel()
        let wanted = (buddyHovered || listHovered) && canShow()
        guard wanted != panel.isVisible else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if wanted, self.canShow() {
                self.place()
                self.panel.orderFrontRegardless()
            } else if !wanted {
                self.panel.orderOut(nil)
            }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (wanted ? Self.showDelay : Self.hideDelay), execute: work)
    }

    /// Beside Mochi: to the left if it fits on that screen, otherwise to the right; bottoms aligned.
    private func place() {
        let anchor = anchorFrame()
        let size = NSSize(width: SessionListLayout.width, height: SessionListLayout.height(sessionCount: store.sessions.count))
        let screen = (NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main)?.visibleFrame ?? anchor
        var x = anchor.minX - size.width - 6
        if x < screen.minX { x = anchor.maxX + 6 }
        var y = anchor.minY + 6
        y = min(max(y, screen.minY), screen.maxY - size.height)
        panel.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true)
    }
}

/// Reports the pointer entering and leaving, even though our app is never active.
final class HoverTrackingView: NSView {
    var onHover: ((Bool) -> Void)?
    private var area: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        self.area = area
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
}
