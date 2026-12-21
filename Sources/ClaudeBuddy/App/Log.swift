import os

/// Unified logging, for questions like "why did the buddy fade?". Watch it with
/// `log stream --level info --predicate 'subsystem == "dev.shivam.ClaudeBuddy"'`.
enum Log {
    /// The buddy's look: ghost and call fading, opacity, click-through.
    static let look = Logger(subsystem: "dev.shivam.ClaudeBuddy", category: "look")
}
