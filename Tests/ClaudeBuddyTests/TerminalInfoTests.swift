import Foundation
import Testing
@testable import ClaudeBuddy

/// The X-… headers come from the environment of whatever runs the hook, and some values end up in
/// AppleScript source (iTerm2 session id, tty) or a process's arguments (WezTerm pane). Anything
/// that doesn't look exactly like the real thing must be dropped.
struct TerminalInfoTests {
    func info(_ name: String, _ value: String) -> TerminalInfo? { TerminalInfo(headers: [name: value]) }

    // MARK: Accepted

    @Test func realisticHeadersAreKept() {
        let info = TerminalInfo(headers: [
            "x-iterm-session-id": "w0t1p0:6C3B1E2A-0F4D-4E9A-9C1B-2D7E5F8A9B0C",
            "x-term-program": "iTerm.app",
            "x-terminal-bundle-id": "com.googlecode.iterm2",
            "x-tty": "/dev/ttys004",
            "x-wezterm-pane": "12",
        ])
        #expect(info == TerminalInfo(itermSessionId: "6C3B1E2A-0F4D-4E9A-9C1B-2D7E5F8A9B0C", termProgram: "iTerm.app",
                                     bundleId: "com.googlecode.iterm2", tty: "/dev/ttys004", weztermPane: "12"))
    }

    @Test(arguments: ["iTerm.app", "Apple_Terminal", "vscode", "WezTerm", "ghostty", "tmux", "WarpTerminal"])
    func knownTermPrograms(_ value: String) {
        #expect(info("x-term-program", value)?.termProgram == value)
    }

    @Test(arguments: ["com.apple.Terminal", "com.todesktop.230313mzl4w4u92", "dev.warp.Warp-Stable"])
    func bundleIds(_ value: String) {
        #expect(info("x-terminal-bundle-id", value)?.bundleId == value)
    }

    @Test(arguments: ["/dev/ttys0", "/dev/ttys004", "/dev/ttys9999"])
    func ttys(_ value: String) {
        #expect(info("x-tty", value)?.tty == value)
    }

    static let surface = "5D2E91B4-3C6A-4F08-A1D7-9B4E60C2F8A3"

    @Test(arguments: [surface, surface.lowercased()])
    func cmuxSurfaceIds(_ value: String) {
        #expect(info("x-cmux-surface-id", value)?.cmuxSurfaceId == value)
    }

    @Test func itermIdWithoutPrefixIsKept() {
        #expect(TerminalInfo.itermUniqueId(from: "6C3B1E2A-0F4D") == "6C3B1E2A-0F4D")
    }

    @Test func emptyOrMissingHeadersGiveNil() {
        #expect(TerminalInfo(headers: [:]) == nil)
        #expect(TerminalInfo(headers: ["x-iterm-session-id": "", "x-term-program": "", "x-tty": "", "x-wezterm-pane": ""]) == nil)
    }

    /// One bad header doesn't take the good ones with it.
    @Test func badHeaderIsDroppedAlone() {
        let info = TerminalInfo(headers: ["x-term-program": "Apple_Terminal", "x-tty": "/dev/ttys004\" & quit"])
        #expect(info == TerminalInfo(termProgram: "Apple_Terminal"))
    }

    // MARK: Rejected

    /// Values that would break out of an AppleScript string, run a shell, or just aren't IDs.
    static let hostile: [String] = [
        "\"",
        "abc\"",
        "abc\\",
        "abc\\\"",
        "ABC\" & do shell script \"touch /tmp/pwned\" & \"",
        "\" & (do shell script \"id\") & \"",
        "abc\nend tell",
        "abc\rdo shell script \"id\"",
        "abc\n",
        "abc\r\n",
        "abc\u{2028}",
        "abc\u{85}",
        "abc\t",
        "abc\u{0}",
        " abc",
        "abc ",
        "a b",
        "$(id)",
        "`id`",
        "abc;id",
        "abc|id",
        "abc&id",
        "abc>x",
        "${IFS}",
        "'",
        "abc'",
        "¬",
        "«data utf8616263»",
        "\u{FF02}",                     // fullwidth quotation mark
        "\u{201C}abc\u{201D}",          // curly quotes
        "ABC\u{200B}",                  // zero-width space
        "\u{202E}CBA",                  // right-to-left override
        "АВС",                          // Cyrillic lookalikes of "ABC"
        "ＡＢＣ",                        // fullwidth "ABC"
        "١٢٣",                          // Arabic-Indic digits
        "A\u{0301}",                    // combining accent
        "abc:def:ghi",
        "../etc/passwd",
        "/dev/../etc/x",
        String(repeating: "a", count: 129),
        String(repeating: "1", count: 10_000),
    ]

    @Test(arguments: hostile)
    func hostileItermSessionIdIsDropped(_ value: String) {
        #expect(info("x-iterm-session-id", value)?.itermSessionId == nil)
        #expect(info("x-iterm-session-id", "w0t1p0:" + value)?.itermSessionId == nil)
    }

    @Test(arguments: hostile)
    func hostileTermProgramIsDropped(_ value: String) {
        #expect(info("x-term-program", value)?.termProgram == nil)
    }

    @Test(arguments: hostile)
    func hostileBundleIdIsDropped(_ value: String) {
        #expect(info("x-terminal-bundle-id", value)?.bundleId == nil)
    }

    @Test(arguments: hostile)
    func hostileWeztermPaneIsDropped(_ value: String) {
        #expect(info("x-wezterm-pane", value)?.weztermPane == nil)
    }

    @Test(arguments: hostile + [
        "/dev/ttys",
        "/dev/ttys12345",
        "/dev/tty004",
        "/dev/ttyp4",
        "/dev/console",
        "/dev/ttys004/../../etc/passwd",
        "/dev/ttys004/",
        "/dev/../dev/ttys004",
        "//dev/ttys004",
        "dev/ttys004",
        "ttys004",
        "/dev/ttys004\n",
        "/dev/ttys004\u{2028}",
        "/dev/ttys004\0",
        "/dev/ttys004\" & do shell script \"id",
        "/dev/ttys-1",
        "/dev/ttys٠٠٤",
        "/dev/ttys００４",
        "／dev／ttys004",
        "/DEV/TTYS004",
    ])
    func hostileTtyIsDropped(_ value: String) {
        #expect(info("x-tty", value)?.tty == nil)
    }

    @Test(arguments: ["0x1F", "1e3", "+1", "-1", "--help", "1.0", "1234567890", "1 2"])
    func weztermPaneIsOnlyDigits(_ value: String) {
        #expect(info("x-wezterm-pane", value)?.weztermPane == nil)
    }

    static let notSurfaces: [String] = [
        "5D2E91B4",
        "5D2E91B43C6A4F08A1D79B4E60C2F8A3",
        "G5D2E91B-3C6A-4F08-A1D7-9B4E60C2F8A3",
        "{5D2E91B4-3C6A-4F08-A1D7-9B4E60C2F8A3}",
        "5D2E91B4-3C6A-4F08-A1D7-9B4E60C2F8A30",
        "5D2E91B4-3C6A-4F08-A1D7-9B4E60C2F8A3\n",
        "5D2E91B4-3C6A-4F08-A1D7-9B4E60C2F8A3\u{2028}",
        "5D2E91B4-3C6A-4F08-A1D7-9B4E60C2F8A3\" & quit & \"",
        "\"5D2E91B4-3C6A-4F08-A1D7-9B4E60C2F8A3",
    ]

    @Test(arguments: hostile + notSurfaces)
    func hostileCmuxSurfaceIdIsDropped(_ value: String) {
        #expect(info("x-cmux-surface-id", value)?.cmuxSurfaceId == nil)
        #expect(CmuxFocus.script(surfaceId: value) == nil)
    }

    @Test func overlongLimits() {
        #expect(info("x-term-program", String(repeating: "a", count: 64))?.termProgram != nil)
        #expect(info("x-term-program", String(repeating: "a", count: 65)) == nil)
        #expect(info("x-terminal-bundle-id", String(repeating: "a", count: 128))?.bundleId != nil)
        #expect(info("x-terminal-bundle-id", String(repeating: "a", count: 129)) == nil)
        #expect(TerminalInfo.itermUniqueId(from: String(repeating: "A", count: 64)) != nil)
        #expect(TerminalInfo.itermUniqueId(from: String(repeating: "A", count: 65)) == nil)
        #expect(info("x-wezterm-pane", "123456789")?.weztermPane != nil)
    }

    /// The header parser splits lines on CRLF only, so a bare LF can end up at the end of a value.
    /// Some Foundation versions let `$` match before it; the whole value has to match.
    @Test func trailingNewlineFromRawRequestIsDropped() {
        let raw = "POST /event HTTP/1.1\r\nX-TTY: /dev/ttys004\n\r\nX-ITerm-Session-Id: w0t1p0:ABC\n\r\n" +
            "X-WezTerm-Pane: 7\n\r\nContent-Length: 0\r\n\r\n"
        guard case .complete(let request) = HookServer.parse(Data(raw.utf8)) else {
            Issue.record("expected complete"); return
        }
        #expect(request.headers["x-tty"] == "/dev/ttys004\n")
        #expect(TerminalInfo(headers: request.headers) == nil)
    }

    @Test func matchesNeedsTheWholeValue() {
        #expect(TerminalInfo.matches("/dev/ttys004", TerminalInfo.ttyPattern))
        #expect(!TerminalInfo.matches("/dev/ttys004\n", TerminalInfo.ttyPattern))
        #expect(!TerminalInfo.matches("", TerminalInfo.weztermPanePattern))
    }

    /// $__CFBundleIdentifier is only used to pick a terminal from a fixed list, never as-is.
    @Test func unknownBundleIdPicksNoApp() {
        #expect(TerminalFocus.app(for: TerminalInfo(bundleId: "com.evil.app")) == nil)
        #expect(TerminalFocus.app(for: TerminalInfo(termProgram: "tmux", bundleId: "com.apple.Terminal")) == TerminalFocus.terminal)
    }

    // MARK: cmux

    /// cmux says "ghostty", so its bundle id decides; with an old hook (no surface id) too.
    @Test(arguments: ["ghostty", "tmux", nil])
    func cmuxIsToldByItsBundleId(_ program: String?) {
        for surface in [Self.surface, nil] {
            let info = TerminalInfo(termProgram: program, bundleId: "com.cmuxterm.app", cmuxSurfaceId: surface)
            #expect(TerminalFocus.app(for: info) == TerminalFocus.cmux)
        }
    }

    @Test func ghosttyIsStillGhostty() {
        for bundle in ["com.mitchellh.ghostty", "com.mitchellh.ghostty.tip", nil] {
            // Even when started from a cmux shell, with its surface id inherited.
            for surface in [Self.surface, nil] {
                let info = TerminalInfo(termProgram: "ghostty", bundleId: bundle, cmuxSurfaceId: surface)
                #expect(TerminalFocus.app(for: info)?.name == "Ghostty")
            }
        }
    }

    /// Terminals and editors started from a cmux shell can inherit its variables.
    @Test func inheritedCmuxVariablesDontMakeItCmux() {
        for (program, app) in [("iTerm.app", TerminalFocus.iTerm), ("Apple_Terminal", TerminalFocus.terminal),
                               ("WezTerm", TerminalFocus.wezTerm), ("vscode", TerminalFocus.vsCode)] {
            let info = TerminalInfo(termProgram: program, bundleId: "com.cmuxterm.app", cmuxSurfaceId: Self.surface)
            #expect(TerminalFocus.app(for: info) == app)
        }
        #expect(TerminalFocus.app(for: TerminalInfo(cmuxSurfaceId: Self.surface)) == nil)
        #expect(TerminalFocus.app(for: TerminalInfo(bundleId: "net.kovidgoyal.kitty", cmuxSurfaceId: Self.surface))?.name == "kitty")
    }

    /// Sessions saved before the field existed still load, and new ones keep it.
    @Test func savedTerminalsWithoutASurfaceIdStillDecode() throws {
        let old = #"{"termProgram":"ghostty","bundleId":"com.cmuxterm.app","tty":"/dev/ttys004"}"#
        #expect(try JSONDecoder().decode(TerminalInfo.self, from: Data(old.utf8)) ==
            TerminalInfo(termProgram: "ghostty", bundleId: "com.cmuxterm.app", tty: "/dev/ttys004"))
        let new = TerminalInfo(termProgram: "ghostty", cmuxSurfaceId: Self.surface)
        #expect(try JSONDecoder().decode(TerminalInfo.self, from: JSONEncoder().encode(new)) == new)
    }

    // MARK: Script source

    /// A saved session (sessions.json) or anything else can hand the focus code a TerminalInfo that
    /// never went through the header checks, so the script builders check again.
    @Test(arguments: hostile)
    func scriptsRefuseHostileValues(_ value: String) {
        #expect(ITermFocus.script(uniqueId: value) == nil)
        #expect(TerminalAppFocus.script(tty: value) == nil)
        #expect(TerminalAppFocus.script(tty: "/dev/ttys004" + value) == nil)
        #expect(WezTermFocus.arguments(pane: value) == nil)
        #expect(CmuxFocus.script(surfaceId: value) == nil)
        #expect(CmuxFocus.script(surfaceId: Self.surface + value) == nil)
    }

    @Test func itermScriptEmbedsTheIdInItsOnlyStringSlot() throws {
        let id = "6C3B1E2A-0F4D-4E9A-9C1B-2D7E5F8A9B0C"
        let source = try #require(ITermFocus.script(uniqueId: id))
        #expect(source.contains("if (unique id of s) is \"\(id)\" then"))
        #expect(source.contains("tell application id \"com.googlecode.iterm2\""))
        #expect(isSafe(source, embedding: id, template: try #require(ITermFocus.script(uniqueId: "X"))))
    }

    @Test func terminalScriptEmbedsTheTtyInItsOnlyStringSlot() throws {
        let source = try #require(TerminalAppFocus.script(tty: "/dev/ttys004"))
        #expect(source.contains("if (tty of t) is \"/dev/ttys004\" then"))
        #expect(isSafe(source, embedding: "/dev/ttys004", template: try #require(TerminalAppFocus.script(tty: "/dev/ttys0"))))
    }

    @Test func cmuxScriptEmbedsTheIdInItsOnlyStringSlot() throws {
        let source = try #require(CmuxFocus.script(surfaceId: Self.surface))
        #expect(source.contains("if (id of t) is \"\(Self.surface)\" then"))
        #expect(source.contains("tell application id \"com.cmuxterm.app\""))
        let template = try #require(CmuxFocus.script(surfaceId: "00000000-0000-0000-0000-000000000000"))
        #expect(isSafe(source, embedding: Self.surface, template: template))
    }

    @Test func weztermArgumentsKeepThePaneAsOneArgument() {
        #expect(WezTermFocus.arguments(pane: "42") == ["cli", "activate-pane", "--pane-id", "42"])
    }

    /// Random strings over an alphabet heavy in AppleScript and shell syntax: whatever gets through
    /// must match the pattern in full and leave the script's structure exactly as the template's.
    @Test func fuzzedValuesNeverChangeTheScriptStructure() throws {
        let alphabet = Array("aZ09-._/:\"\\'\n\r\t &|;$`(){}«»¬ttysdev") + ["\u{2028}", "\u{FF02}", "А", "\u{0}"]
        var rng = SeededGenerator(seed: 0xC1A0DE)
        let iterm = try #require(ITermFocus.script(uniqueId: "X"))
        let terminal = try #require(TerminalAppFocus.script(tty: "/dev/ttys0"))
        for _ in 0..<5_000 {
            let length = Int.random(in: 1...24, using: &rng)
            let value = String((0..<length).map { _ in alphabet.randomElement(using: &rng)! })
            if let source = ITermFocus.script(uniqueId: value) {
                #expect(TerminalInfo.matches(value, TerminalInfo.itermIdPattern))
                #expect(isSafe(source, embedding: value, template: iterm))
            }
            for tty in [value, "/dev/ttys" + value] {
                if let source = TerminalAppFocus.script(tty: tty) {
                    #expect(isSafe(source, embedding: tty, template: terminal))
                }
            }
        }
    }

    /// The source has the same quotes, backslashes and lines as the template, and the value has
    /// none of the characters that could end a string literal or start a new statement.
    func isSafe(_ source: String, embedding value: String, template: String) -> Bool {
        func count(_ s: String, _ c: Character) -> Int { s.filter { $0 == c }.count }
        let forbidden = CharacterSet(charactersIn: "\"\\'«»¬&|;$`()").union(.whitespacesAndNewlines).union(.controlCharacters)
        return value.unicodeScalars.allSatisfy { $0.isASCII && !forbidden.contains($0) }
            && count(source, "\"") == count(template, "\"")
            && count(source, "\\") == count(template, "\\")
            && source.components(separatedBy: .newlines).count == template.components(separatedBy: .newlines).count
            && !source.contains("do shell script")
    }
}

/// Deterministic random numbers (SplitMix64), so a fuzz failure reproduces.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
