import AppKit

MainActor.assumeIsolated {
    let app = NSApplication.shared

    if let flag = CommandLine.arguments.firstIndex(of: "--snapshot") {
        let dir = CommandLine.arguments.indices.contains(flag + 1) ? CommandLine.arguments[flag + 1] : "."
        Snapshot.run(outputDirectory: dir)
        exit(0)
    }

    // `ClaudeBuddy --gallery <file.png>` renders every buddy in every state on one sheet (scripts/gallery.sh).
    if let flag = CommandLine.arguments.firstIndex(of: "--gallery") {
        let file = CommandLine.arguments.indices.contains(flag + 1) ? CommandLine.arguments[flag + 1] : "gallery.png"
        Snapshot.gallery(to: file)
        exit(0)
    }

    // `ClaudeBuddy --icon <dir.iconset>` renders the app icon at every size (scripts/icon.sh).
    if let flag = CommandLine.arguments.firstIndex(of: "--icon") {
        let dir = CommandLine.arguments.indices.contains(flag + 1) ? CommandLine.arguments[flag + 1] : "AppIcon.iconset"
        AppIcon.write(toIconset: dir)
        exit(0)
    }

    // Debug: `ClaudeBuddy --focus <iTerm2 unique id>` runs the click-to-focus code path once.
    if let flag = CommandLine.arguments.firstIndex(of: "--focus"), CommandLine.arguments.indices.contains(flag + 1) {
        print(ITermFocus.focus(uniqueId: CommandLine.arguments[flag + 1]))
        exit(0)
    }

    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
