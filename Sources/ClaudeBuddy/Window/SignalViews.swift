import SwiftUI

// How the hook's signals (Model/SessionSignals.swift) show: the usage limit's bubble and status
// line, the todo or task list's progress in the session list, and the account's usage windows.

extension SessionStore.Session {
    /// The bubble over a buddy resting on a usage limit: "Limit · back at 3:45pm", or "Usage limit"
    /// when Claude Code didn't say when it resets. Nil when there's no limit.
    var limitTitle: String? {
        guard let limit else { return nil }
        return limit.resets.map { "Limit · back at \($0)" } ?? "Usage limit"
    }

    /// The session list's line for it (the same words).
    var limitLine: String? { limitTitle }
}

/// "3/7" with a tiny bar under it, for a session's todo list. The bar shows only while the session
/// works; the count stays until the list is replaced or done with.
struct TodoProgressView: View {
    let progress: TodoProgress
    var active = true

    var body: some View {
        HStack(spacing: 3) {
            if active {
                ZStack(alignment: .leading) {
                    Capsule().fill(.secondary.opacity(0.25))
                    Capsule().fill(Color(red: 0.36, green: 0.60, blue: 0.96))
                        .frame(width: 18 * CGFloat(progress.done) / CGFloat(max(progress.total, 1)))
                }
                .frame(width: 18, height: 3.5)
            }
            Text("\(progress.done)/\(progress.total)")
                .font(.system(size: 10.5, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .fixedSize()
        .layoutPriority(1)
        .help("\(progress.done) of \(progress.total) todos done")
    }
}

extension RateLimits {
    /// What to color the usage label by: orange from 80%, red from 95% (like the context gauge).
    func tint(now: Date) -> Color {
        let highest = highest(now: now) ?? 0
        return highest >= Self.criticalAt ? MochiPalette.alert : highest >= Self.highAt ? .orange : .secondary
    }
}

/// "5h 72% · 7d 31%": how much of the account's usage windows is spent, at the top of the session list.
struct RateLimitLabel: View {
    let text: String
    let tint: Color
    var details: String?

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium, design: .rounded).monospacedDigit())
            .foregroundStyle(tint)
            .lineLimit(1)
            .fixedSize()
            .help(details ?? "")
    }
}
