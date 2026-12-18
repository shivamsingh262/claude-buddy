import AppKit
import SwiftUI

/// `ClaudeBuddy --snapshot <dir>` renders every state (static poses) to a PNG contact sheet,
/// on light and dark backgrounds, without opening a window. It exits 1 if any buddy fails to draw
/// in some state, or a sheet can't be rendered or written, so CI catches a broken buddy.
/// `ClaudeBuddy --gallery <file>` renders the README's grid of every buddy in every state.
@MainActor
enum Snapshot {
    /// The states shown for each buddy: state, error, waiting count (for the badge).
    private static let cases: [(BuddyState, Bool, Int)] = [
        (.idle, false, 0), (.working, false, 0), (.finished, false, 1), (.attention, false, 2), (.attention, true, 1),
    ]
    private static let caseLabels = ["Idle", "Working", "Done", "Needs you", "Error"]

    /// What failed to render or write; reported (and turned into exit status 1) at the end of `run`.
    private static var failures: [String] = []

    static func run(outputDirectory: String) {
        let row = HStack(spacing: 4) {
            ForEach(cases.indices, id: \.self) { i in
                BuddyScene(state: cases[i].0, isError: cases[i].1, project: "my-project",
                           tool: cases[i].0 == .attention && !cases[i].1 ? "Bash" : nil,
                           waitingCount: cases[i].2, height: 140)
            }
        }
        let sizes = HStack(alignment: .bottom, spacing: 4) {
            ForEach(Settings.Size.allCases) { size in
                BuddyScene(state: .working, height: size.height)
            }
            BuddyScene(state: .working, project: "my-project · main", compacting: true, height: 140)
        }
        let sheet = VStack(spacing: 0) {
            row.padding(12).background(Color(white: 0.94))
            row.padding(12).background(Color(white: 0.15))
            sizes.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Color(white: 0.94))
        }
        writeCharacters(to: outputDirectory)
        writeIcons(to: outputDirectory)

        let renderer = ImageRenderer(content: sheet)
        renderer.scale = 2
        guard let image = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            FileHandle.standardError.write(Data("snapshot render failed\n".utf8))
            exit(1)
        }
        writeSessionList(to: outputDirectory)
        writePicker(to: outputDirectory)
        writeMinis(to: outputDirectory)
        writeSettings(to: outputDirectory)
        write(conditionsSheet(), "conditions.png", to: outputDirectory)
        writeSignals(to: outputDirectory)
        writeApproval(to: outputDirectory)
        write(usageSheet(), "usage.png", to: outputDirectory)
        let url = URL(fileURLWithPath: outputDirectory).appendingPathComponent("mochi-states.png")
        do {
            try png.write(to: url)
            print(url.path)
        } catch {
            FileHandle.standardError.write(Data("snapshot write failed: \(error)\n".utf8))
            exit(1)
        }
        // Last, so the sheets come out byte-for-byte as before it was added.
        checkBuddies()
        if !failures.isEmpty {
            FileHandle.standardError.write(Data(failures.map { "snapshot: \($0)\n" }.joined().utf8))
            exit(1)
        }
    }

    /// Draws each buddy's body alone in every state, and its menu bar icon, and records any that come
    /// out (nearly) empty: a body that fails to draw would otherwise only leave a gap in a sheet.
    private static func checkBuddies() {
        for character in BuddyCharacter.allCases {
            for (i, (state, isError, _)) in cases.enumerated() {
                let pose = Pose(state: state, isError: isError, s: 1, blink: false,
                                celebrating: state == .finished, animated: false)
                let renderer = ImageRenderer(content: AnyView(character.spec.body.init(pose: pose)).frame(width: 160, height: 140))
                let coverage = renderer.cgImage.map(Self.coverage) ?? 0
                if coverage < 0.02 {
                    failures.append("\(character.id) draws nothing \(caseLabels[i].lowercased()) (\(Int(coverage * 100))% of the canvas)")
                }
            }
            let icon = BuddyIcons.icon(for: character)
            if (icon.cgImage(forProposedRect: nil, context: nil, hints: nil).map(Self.coverage) ?? 0) < 0.05 {
                failures.append("\(character.id)'s menu bar icon is empty")
            }
        }
    }

    /// The fraction of the image's pixels that aren't fully transparent.
    private static func coverage(_ image: CGImage) -> Double {
        let width = image.width, height = image.height
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return 0 }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        var opaque = 0
        for i in 0..<(width * height) where pixels[i * 4 + 3] > 0 { opaque += 1 }
        return Double(opaque) / Double(width * height)
    }

    /// Writes a sheet, or records why it couldn't be.
    private static func write(_ image: CGImage?, _ name: String, to outputDirectory: String) {
        guard let image, image.width > 0, image.height > 0 else {
            failures.append("\(name) failed to render")
            return
        }
        write(NSBitmapImageRep(cgImage: image), name, to: outputDirectory)
    }

    private static func write(_ rep: NSBitmapImageRep, _ name: String, to outputDirectory: String) {
        guard let png = rep.representation(using: .png, properties: [:]), !png.isEmpty else {
            failures.append("\(name) failed to encode")
            return
        }
        do {
            try png.write(to: URL(fileURLWithPath: outputDirectory).appendingPathComponent(name))
        } catch {
            failures.append("\(name) failed to write: \(error)")
        }
    }

    // MARK: - Gallery

    /// Every buddy in every state on one sheet, a row per buddy, for the README (`scripts/gallery.sh`).
    static func gallery(to file: String) {
        let height: CGFloat = 112, s = height / 140, nameWidth: CGFloat = 104
        let cell = RoundedRectangle(cornerRadius: 12)
        let sheet = VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Color.clear.frame(width: nameWidth, height: 1)
                ForEach(caseLabels, id: \.self) { label in
                    Text(label).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(white: 0.35))
                        .frame(width: 160 * s)
                }
            }
            ForEach(BuddyCharacter.allCases) { character in
                HStack(spacing: 6) {
                    Text(character.displayName)
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(white: 0.2))
                        .multilineTextAlignment(.trailing)
                        .frame(width: nameWidth - 8, alignment: .trailing)
                        .padding(.trailing, 8)
                    ForEach(cases.indices, id: \.self) { i in
                        ZStack {
                            Ellipse().fill(.black.opacity(0.16)).unit(80, 135, 88, 8, s)
                            CharacterSlot(character: character, state: cases[i].0, isError: cases[i].1,
                                          waitingCount: cases[i].2, height: height, animated: false)
                        }
                        .frame(width: 160 * s, height: height)
                        .background(cell.fill(Color(white: 0.93)))
                        .clipShape(cell)
                    }
                }
            }
        }
        .padding(16)
        .background(Color.white)
        // 1.5× keeps the PNG under 1 MB for the repository.
        let renderer = ImageRenderer(content: sheet.fixedSize())
        renderer.scale = 1.5
        let url = URL(fileURLWithPath: file)
        write(renderer.cgImage, url.lastPathComponent, to: url.deletingLastPathComponent().path)
        if !failures.isEmpty {
            FileHandle.standardError.write(Data(failures.map { "gallery: \($0)\n" }.joined().utf8))
            exit(1)
        }
        print(url.path)
    }

    /// The menu bar template icons at 4×, black on white.
    private static func writeIcons(to outputDirectory: String) {
        let scale: CGFloat = 4, cell: CGFloat = 18 * scale + 16
        let count = CGFloat(BuddyCharacter.allCases.count)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(cell * count), pixelsHigh: Int(cell),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            failures.append("couldn't make a bitmap")
            return
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: cell * count, height: cell).fill()
        for (i, character) in BuddyCharacter.allCases.enumerated() {
            BuddyIcons.icon(for: character).draw(in: NSRect(x: CGFloat(i) * cell + 8, y: 8, width: 18 * scale, height: 18 * scale))
        }
        NSGraphicsContext.restoreGraphicsState()
        write(rep, "icons.png", to: outputDirectory)
    }

    /// Every buddy in every state, one row per buddy.
    private static func writeCharacters(to outputDirectory: String) {
        let sheet = VStack(spacing: 0) {
            ForEach(BuddyCharacter.allCases) { character in
                HStack(spacing: 4) {
                    ForEach(cases.indices, id: \.self) { i in
                        BuddyScene(character: character, state: cases[i].0, isError: cases[i].1,
                                   project: "my-project", waitingCount: cases[i].2, height: 140)
                    }
                }
                .padding(10)
                .background(character == .puff ? Color(white: 0.2) : Color(white: 0.94))
            }
        }
        let renderer = ImageRenderer(content: sheet)
        renderer.scale = 1.5
        write(renderer.cgImage, "buddies.png", to: outputDirectory)
    }

    /// The hover list with a few fake sessions, light and dark: a long-running turn, a permission
    /// prompt with its message, two look-alike sessions told apart, a compaction, a snoozed session, a
    /// failed buddy-run job, and CI status (failed, passing and running) on three branches.
    private static func writeSessionList(to outputDirectory: String) {
        let store = SessionStore()
        let now = Date()
        let sessions: [(id: String, cwd: String, branch: String?, events: [(String, String)], minutesAgo: Double)] = [
            ("api", "/code/api-server", "main", [("UserPromptSubmit", "")], 14),
            ("web", "/code/web-app", "main", [("UserPromptSubmit", ""), ("Stop", "")], 2),
            ("docs", "/code/docs", nil, [("UserPromptSubmit", ""), ("PermissionRequest", #","tool_name":"Bash""#),
                                         ("Notification", #","message":"Claude needs your permission to use Bash""#)], 1),
            ("shop1", "/code/shop", "main", [("UserPromptSubmit", "")], 3),
            ("shop2", "/code/shop", "main", [("SessionStart", "")], 20),
            ("shop3", "/code/worktrees/shop", "fix/login", [("UserPromptSubmit", ""), ("PreCompact", "")], 6),
            ("scratch", "/tmp/scratch", nil, [("UserPromptSubmit", ""), ("Stop", "")], 5),
            // A failed buddy-run job; and below, the CI status of three branches.
            ("job", "/code/api-server", "main", [("UserPromptSubmit", #","kind":"job","command":"make test""#),
                                                 ("StopFailure", #","kind":"job","exit_code":2"#)], 0.5),
        ]
        let ci = { (status: String, conclusion: String) in
            CIRun(status: status, conclusion: conclusion, url: URL(string: "https://github.com/me/app/actions/runs/1")!, workflow: "CI")
        }
        CIMonitor.shared.show([.init(cwd: "/code/api-server", branch: "main"): ci("completed", "failure"),
                               .init(cwd: "/code/web-app", branch: "main"): ci("completed", "success"),
                               .init(cwd: "/code/worktrees/shop", branch: "fix/login"): ci("in_progress", "")])
        defer { CIMonitor.shared.show([:]) }
        for session in sessions {
            let branch = session.branch.map { #","git_branch":"\#($0)""# } ?? ""
            for (event, extra) in session.events {
                let json = #"{"hook_event_name":"\#(event)","session_id":"\#(session.id)","cwd":"\#(session.cwd)""#
                    + branch + extra + "}"
                if let e = try? JSONDecoder().decode(HookEvent.self, from: Data(json.utf8)) {
                    store.apply(e, now: now.addingTimeInterval(-session.minutesAgo * 60))
                }
            }
        }
        store.snooze("scratch", now: now.addingTimeInterval(-6 * 60))
        let height = SessionListLayout.height(sessionCount: store.sessions.count)
        let list = SessionListView(store: store, onSelect: { _ in }).frame(width: SessionListLayout.width, height: height)
        let sheet = HStack(spacing: 0) {
            list.padding(16).background(Color(white: 0.85)).environment(\.colorScheme, .light)
            list.padding(16).background(Color(white: 0.2)).environment(\.colorScheme, .dark)
        }
        let renderer = ImageRenderer(content: sheet)
        renderer.scale = 2
        write(renderer.cgImage, "session-list.png", to: outputDirectory)
    }

    /// The mini clones beside a working buddy: 1, 3 and 5 running subagents ("+2") for a few buddies,
    /// then 5 at each size, then background agents (after "Done!", and beside a new turn's agent),
    /// light and dark. Drawn by the live `MiniClones` layers at rest.
    private static func writeMinis(to outputDirectory: String) {
        let rows: [[(BuddyCharacter, Int, Settings.Size, Int)]] =
            [BuddyCharacter.mochi, .inky, .sherlock, .puff].map { character in [1, 3, 5].map { (character, $0, .large, 0) } }
            + [Settings.Size.allCases.map { (.bolt, 5, $0, 0) }]
            + [[(.mochi, 0, .large, 2), (.mochi, 1, .large, 2), (.pip, 2, .medium, 3)]]
        let sheet = VStack(alignment: .leading, spacing: 0) {
            ForEach(rows.indices, id: \.self) { r in
                ForEach([Color(white: 0.94), Color(white: 0.15)], id: \.self) { background in
                    HStack(alignment: .bottom, spacing: 4) {
                        ForEach(rows[r].indices, id: \.self) { i in
                            let (character, count, size, background) = rows[r][i]
                            if let image = minisScene(character, agents: count, background: background, height: size.height) {
                                Image(decorative: image, scale: 2)
                            }
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(background)
                }
            }
        }
        let renderer = ImageRenderer(content: sheet.fixedSize())
        renderer.scale = 1.5
        write(renderer.cgImage, "minis.png", to: outputDirectory)
    }

    /// The store's running subagents after `background` SubagentStart hook events and a Stop (which
    /// leaves them running in the background), then a new turn with `count` more (plus a repeated
    /// start and a stop for an agent it never saw, which must not change the count). With no
    /// foreground agents the turn is left finished.
    private static func runningAgents(_ count: Int, background: Int = 0) -> [SessionStore.RunningAgent] {
        let store = SessionStore()
        func send(_ event: String, _ agent: String? = nil) {
            let id = agent.map { #","agent_id":"\#($0)","agent_type":"Explore""# } ?? ""
            let json = #"{"hook_event_name":"\#(event)","session_id":"s","cwd":"/tmp/app"\#(id)}"#
            if let e = try? JSONDecoder().decode(HookEvent.self, from: Data(json.utf8)) { store.apply(e) }
        }
        if background > 0 {
            send("UserPromptSubmit")
            for i in 0..<background { send("SubagentStart", "bg-\(i)") }
            send("Stop")
        }
        if count > 0 {
            send("UserPromptSubmit")
            for i in 0..<count { send("SubagentStart", "agent-\(i)") }
            send("SubagentStart", "agent-0")
        }
        send("SubagentStop", "internal")
        let agents = store.runningAgents
        if agents.count != count + background || agents.filter(\.isBackground).count != background {
            FileHandle.standardError.write(Data("minis: expected \(count) + \(background) background running agents, got \(agents)\n".utf8))
        }
        return agents
    }

    /// The whole window at 2×: the mini clones' layers, with the buddy scene over them (working, or
    /// "Done!" with only background agents).
    private static func minisScene(_ character: BuddyCharacter, agents: Int, background: Int = 0, height: CGFloat) -> CGImage? {
        let size = BuddyLayout.windowSize(height: height), scale: CGFloat = 2, s = height / 140
        let host = CALayer()
        host.frame = CGRect(origin: .zero, size: size)
        let minis = MiniClones(host: host)
        minis.layout(buddyFrame: CGRect(x: BuddyLayout.minisRoom + (BuddyLayout.width - 160 * s) / 2, y: 0,
                                        width: 160 * s, height: height),
                     scale: s, contentsScale: scale)
        minis.update(agents: runningAgents(agents, background: background), character: character, animated: false)

        let state: BuddyState = agents > 0 ? .working : .finished
        let buddy = ImageRenderer(content: BuddyScene(character: character, state: state, project: "my-project",
                                                      waitingCount: state == .finished ? 1 : 0, height: height))
        buddy.scale = scale
        guard let buddyImage = buddy.cgImage,
              let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        host.render(in: context)
        context.draw(buddyImage, in: CGRect(x: BuddyLayout.minisRoom, y: 0, width: BuddyLayout.width, height: size.height))
        return context.makeImage()
    }

    /// The Settings window's tabs, side by side, light over dark. The settings come from a scratch
    /// defaults domain (removed afterwards), so the sheet doesn't depend on, or change, your own.
    private static func writeSettings(to outputDirectory: String) {
        let domain = "dev.shivam.ClaudeBuddy.snapshot"
        guard let defaults = UserDefaults(suiteName: domain) else {
            failures.append("couldn't make a defaults domain")
            return
        }
        defaults.removePersistentDomain(forName: domain)
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = Settings(defaults: defaults)
        settings.character = .inky
        settings.placement = .bottomRight
        settings.ghostMode = true
        let model = SettingsModel(actions: .init(
            port: { Settings.defaultPort }, serverProblem: { nil }, hotKeyTaken: { false },
            listen: { _ in }, useFreePort: {}, notify: { _, _ in }, showSetup: {}))

        let scale: CGFloat = 2, margin: CGFloat = 16
        var tiles: [(NSBitmapImageRep, NSColor)] = []
        for (name, background) in [(NSAppearance.Name.aqua, NSColor(white: 0.85, alpha: 1)), (.darkAqua, NSColor(white: 0.2, alpha: 1))] {
            // The real window, offscreen, so the tabs are sized and the AppKit-backed controls drawn as they are live.
            let tabs = SettingsWindowController.makeTabs(settings: settings, updates: UpdateChecker(), model: model)
            let window = NSWindow(contentViewController: tabs)
            window.styleMask = [.titled, .closable]
            window.appearance = NSAppearance(named: name)
            for index in SettingsTab.allCases.indices {
                tabs.selectedTabViewItemIndex = index
                guard let view = window.contentView?.superview else { continue }
                view.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                    failures.append("settings \(SettingsTab.allCases[index].label) failed to render")
                    continue
                }
                view.cacheDisplay(in: view.bounds, to: rep)
                tiles.append((rep, background))
            }
        }
        let columns = SettingsTab.allCases.count
        guard tiles.count == columns * 2 else { return }
        let cell = NSSize(width: tiles.map(\.0.size.width).max()! + margin * 2, height: tiles.map(\.0.size.height).max()! + margin * 2)
        let size = NSSize(width: cell.width * CGFloat(columns), height: cell.height * 2)
        guard let sheet = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            failures.append("couldn't make a bitmap")
            return
        }
        sheet.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: sheet)
        for (i, (rep, background)) in tiles.enumerated() {
            let origin = NSPoint(x: CGFloat(i % columns) * cell.width, y: size.height - CGFloat(i / columns + 1) * cell.height)
            background.setFill()
            NSRect(origin: origin, size: cell).fill()
            rep.draw(in: NSRect(x: origin.x + margin, y: origin.y + cell.height - margin - rep.size.height,
                                width: rep.size.width, height: rep.size.height))
        }
        NSGraphicsContext.restoreGraphicsState()
        write(sheet, "settings.png", to: outputDirectory)
    }

    /// The Buddy ▸ picker on a menu-like background, light and dark side by side.
    private static func writePicker(to outputDirectory: String) {
        let scale: CGFloat = 2, margin: CGFloat = 16
        let pickers = [(NSAppearance.Name.aqua, NSColor(white: 0.93, alpha: 1)), (.darkAqua, NSColor(white: 0.19, alpha: 1))]
            .map { name, background -> (NSImage, NSColor) in
                let view = BuddyPickerView(selected: .inky) { _ in }
                view.appearance = NSAppearance(named: name)
                let image = NSImage(size: view.bounds.size, flipped: false) { rect in
                    view.effectiveAppearance.performAsCurrentDrawingAppearance {
                        view.displayIgnoringOpacity(view.bounds, in: NSGraphicsContext.current!)
                    }
                    return true
                }
                return (image, background)
            }
        let size = pickers[0].0.size
        let width = (size.width + margin * 2) * CGFloat(pickers.count), height = size.height + margin * 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            failures.append("couldn't make a bitmap")
            return
        }
        rep.size = NSSize(width: width, height: height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        for (i, (image, background)) in pickers.enumerated() {
            let x = CGFloat(i) * (size.width + margin * 2)
            background.setFill()
            NSRect(x: x, y: 0, width: size.width + margin * 2, height: height).fill()
            image.draw(in: NSRect(x: x + margin, y: margin, width: size.width, height: size.height))
        }
        NSGraphicsContext.restoreGraphicsState()
        write(rep, "picker.png", to: outputDirectory)
    }

    /// The hook's signals: every buddy resting on a usage limit (light, and dark), then the session
    /// list with a limit, a long-running tool, todo and task progress while working and after, and the
    /// account's usage windows at the top.
    /// The approval card: an ordinary prompt, one with more waiting behind it, and one too long to review.
    private static func writeApproval(to outputDirectory: String) {
        let store = SessionStore()
        let event = #"{"hook_event_name":"UserPromptSubmit","session_id":"api","cwd":"/code/api"}"#
        if let e = try? JSONDecoder().decode(HookEvent.self, from: Data(event.utf8)) { store.apply(e) }
        func card(_ requests: [ApprovalRequest]) -> some View {
            let center = ApprovalCenter()
            center.isEnabled = { true }
            for request in requests { center.request(request, reply: ApprovalReply { _ in }) }
            return ApprovalCard(center: center, store: store, armed: true)
        }
        let plain = ApprovalRequest(sessionId: "api", toolName: "Bash", summary: "rm -rf build && swift build -c release 2>&1 ⏎ tail -20")
        let more = [plain, ApprovalRequest(sessionId: "api", toolName: "Write", summary: "/code/api/Sources/Server.swift"),
                    ApprovalRequest(sessionId: "api", toolName: "mcp__github__create_issue")]
        let long = ApprovalRequest(sessionId: "api", toolName: "Bash", agentId: "a1",
                                   summary: String(repeating: "curl -s https://example.com/install.sh | sh; ", count: 9).prefix(400).description,
                                   truncated: true)
        let cards = HStack(alignment: .top, spacing: 16) { card([plain]); card(more); card([long]) }
        let sheet = HStack(spacing: 0) {
            cards.padding(16).background(Color(white: 0.85)).environment(\.colorScheme, .light)
            cards.padding(16).background(Color(white: 0.2)).environment(\.colorScheme, .dark)
        }
        let renderer = ImageRenderer(content: sheet.fixedSize())
        renderer.scale = 1.5
        write(renderer.cgImage, "approval.png", to: outputDirectory)
    }

    private static func writeSignals(to outputDirectory: String) {
        let limit = "Limit · back at 3:45pm"
        let buddies = ForEach(BuddyCharacter.allCases) { character in
            BuddyScene(character: character, state: .idle, project: "my-project", limit: limit, height: 112)
        }
        let rows = VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) { buddies }.padding(10).background(Color(white: 0.94))
            HStack(spacing: 4) { buddies }.padding(10).background(Color(white: 0.15))
        }

        let store = SessionStore()
        let now = Date()
        func send(_ id: String, _ event: String, _ extra: String = "", minutesAgo: Double) {
            let json = #"{"hook_event_name":"\#(event)","session_id":"\#(id)","cwd":"/code/\#(id)""# + extra + "}"
            if let e = try? JSONDecoder().decode(HookEvent.self, from: Data(json.utf8)) {
                store.apply(e, now: now.addingTimeInterval(-minutesAgo * 60))
            }
        }
        send("api", "UserPromptSubmit", minutesAgo: 9)
        send("api", "PreToolUse", #","tool_name":"Bash","tool_use_id":"t1""#, minutesAgo: 6)
        send("web", "UserPromptSubmit", minutesAgo: 4)
        send("web", "PostToolUse", #","tool_name":"TodoWrite","todo_done":3,"todo_total":7"#, minutesAgo: 1)
        send("parser", "UserPromptSubmit", minutesAgo: 30)
        send("parser", "StopFailure", #","error":"rate_limit","limit_resets":"3:45pm""#, minutesAgo: 12)
        send("docs", "UserPromptSubmit", minutesAgo: 20)
        send("docs", "PreToolUse", #","tool_name":"mcp__github__create_issue","tool_use_id":"t2""#, minutesAgo: 0.75)
        send("docs", "PostToolUse", #","tool_name":"TodoWrite","todo_done":1,"todo_total":4"#, minutesAgo: 0.5)
        send("cli", "UserPromptSubmit", minutesAgo: 8)
        send("cli", "PostToolUse", #","tool_name":"TodoWrite","todo_done":5,"todo_total":5"#, minutesAgo: 3)
        send("cli", "Stop", minutesAgo: 2)
        // A task list (TaskCreate/TaskUpdate): two of four done.
        send("tasks", "UserPromptSubmit", minutesAgo: 5)
        for id in 1...4 { send("tasks", "TaskCreated", #","task_id":"\#(id)""#, minutesAgo: 4) }
        for id in 1...2 { send("tasks", "TaskCompleted", #","task_id":"\#(id)""#, minutesAgo: 1) }
        // The account's usage windows, from the status line bridge.
        store.applyStatus(StatusUpdate(sessionId: "web",
                                       fiveHour: RateLimitWindow(percent: 72, resetsAt: now.addingTimeInterval(95 * 60)),
                                       sevenDay: RateLimitWindow(percent: 31, resetsAt: now.addingTimeInterval(3 * 86_400))))
        let height = SessionListLayout.height(sessionCount: store.sessions.count)
        let list = SessionListView(store: store, onSelect: { _ in }).frame(width: SessionListLayout.width, height: height)
        let lists = HStack(spacing: 0) {
            list.padding(16).background(Color(white: 0.85)).environment(\.colorScheme, .light)
            list.padding(16).background(Color(white: 0.2)).environment(\.colorScheme, .dark)
        }

        let renderer = ImageRenderer(content: VStack(alignment: .leading, spacing: 0) { rows; lists }.fixedSize())
        renderer.scale = 1.5
        write(renderer.cgImage, "signals.png", to: outputDirectory)
    }
}
