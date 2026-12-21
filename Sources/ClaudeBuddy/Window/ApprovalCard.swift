import AppKit
import Combine
import SwiftUI

/// The permission prompt waiting for you, with Allow and Deny (see Approvals.swift). Claude Code's own
/// prompt in the terminal stays open the whole time and works as always.
struct ApprovalCard: View {
    static let width: CGFloat = 320

    @ObservedObject var center: ApprovalCenter
    @ObservedObject var store: SessionStore
    /// Allow already usable (for `--snapshot`, which never waits).
    var armed = false

    var body: some View {
        if let item = center.pending.first {
            ApprovalCardContent(item: item, project: project(of: item.request), more: center.pending.count - 1,
                                armed: armed, decide: { center.decide(item.id, $0) })
                .id(item.id)   // a new card starts disarmed, even when the one before was answered a moment ago
        }
    }

    private func project(of request: ApprovalRequest) -> String {
        let name = store.sessions[request.sessionId].map(store.name(of:)) ?? "Claude Code"
        return request.agentId == nil ? name : "\(name) · subagent"
    }
}

private struct ApprovalCardContent: View {
    let item: ApprovalCenter.Pending
    let project: String
    let more: Int
    let decide: (ApprovalDecision?) -> Void
    /// Allow is off for the first moments (ApprovalCenter.armDelay).
    @State private var armed: Bool

    init(item: ApprovalCenter.Pending, project: String, more: Int, armed: Bool, decide: @escaping (ApprovalDecision?) -> Void) {
        self.item = item
        self.project = project
        self.more = more
        self.decide = decide
        _armed = State(initialValue: armed)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(MochiPalette.alert).frame(width: 8, height: 8)
                Text(project)
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if more > 0 {
                    Text("+\(more)")
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.primary.opacity(0.1)))
                        .fixedSize()
                        .help("\(more) more waiting behind this one")
                }
                Spacer(minLength: 4)
                Text("wants to use \(item.request.toolLabel)")
                    .font(.system(size: 11.5, design: .rounded))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            Text(item.request.summary.isEmpty ? "No details to show" : item.request.summary)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(item.request.summary.isEmpty ? .secondary : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.07)))
            if item.request.truncated {
                Label("Too long to review here. Decide in the terminal.", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button("Ask in Terminal") { decide(nil) }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, design: .rounded))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .help("Close this card and answer Claude Code's prompt in the terminal")
                Spacer(minLength: 4)
                Button("Deny") { decide(.deny) }
                    .help("Tell Claude no")
                Button("Allow Once") { decide(.allow) }
                    .disabled(item.request.truncated || !armed)
                    .help(item.request.truncated ? "Too long to review here"
                          : armed ? "Let Claude do this once" : "Just a moment…")
            }
            .controlSize(.small)
        }
        .padding(12)
        .frame(width: ApprovalCard.width, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(MochiPalette.alert.opacity(0.55), lineWidth: 1.5))
        .task {
            guard !armed else { return }
            try? await Task.sleep(for: .seconds(ApprovalCenter.armDelay))
            armed = true
        }
    }
}

/// Shows the card above the buddy while there's something to approve.
@MainActor
final class ApprovalController {
    private let center: ApprovalCenter
    private let store: SessionStore
    private let panel = BuddyPanel()
    private let host: FirstMouseHostingView<ApprovalCard>
    private var subscription: AnyCancellable?

    /// The buddy window's frame in screen coordinates.
    var anchorFrame: () -> NSRect = { .zero }
    /// False while the buddy is hidden or in the way of a full-screen app.
    var canShow: () -> Bool = { true }

    init(center: ApprovalCenter, store: SessionStore) {
        self.center = center
        self.store = store
        panel.hasShadow = true
        host = FirstMouseHostingView(rootView: ApprovalCard(center: center, store: store))
        host.sizingOptions = []
        panel.contentView = host
        // The next turn: @Published fires before the value is stored, and the card needs its new content to size.
        subscription = center.$pending
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.update() }
    }

    func update() {
        guard !center.pending.isEmpty, canShow() else { return panel.orderOut(nil) }
        panel.setFrame(frame(for: NSSize(width: ApprovalCard.width, height: measuredHeight())), display: true)
        panel.orderFrontRegardless()
    }

    /// How tall the card is for what's pending now. Asked of a fresh view: the live one only catches up
    /// with a change in its next layout pass, after this runs.
    private func measuredHeight() -> CGFloat {
        let probe = NSHostingView(rootView: ApprovalCard(center: center, store: store, armed: true))
        probe.layoutSubtreeIfNeeded()
        return max(probe.fittingSize.height, 90)
    }

    /// Above the buddy and its bubble, centred on the buddy; below it when there's no room above.
    private func frame(for size: NSSize) -> NSRect {
        let anchor = anchorFrame()
        let screen = (NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main)?.visibleFrame ?? anchor
        // The buddy's column is at the right of its window (the mini clones stand to its left).
        var x = anchor.maxX - BuddyLayout.width / 2 - size.width / 2
        var y = anchor.maxY + 6
        if y + size.height > screen.maxY { y = anchor.minY - size.height - 6 }
        x = min(max(x, screen.minX + 6), screen.maxX - size.width - 6)
        y = min(max(y, screen.minY + 6), screen.maxY - size.height - 6)
        return NSRect(origin: NSPoint(x: x, y: y), size: size)
    }
}
