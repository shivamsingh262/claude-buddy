import AppKit
import SwiftUI

/// The app icon: Mochi peeking over the top of a terminal window, drawn with Mochi's own body.
/// `ClaudeBuddy --icon <dir.iconset>` renders it at each size, and `scripts/icon.sh` turns them into
/// `Resources/AppIcon.icns`. Coordinates are pixels of the 1024×1024 icon; smaller sizes render the
/// same drawing scaled down.
///
/// The 16 and 32 pixel images are left out on purpose. macOS 27 puts whatever an .icns has in those
/// slots inside a dark tile of its own; without them it scales the 128 pixel image down, with no tile.
@MainActor
enum AppIcon {
    static func write(toIconset directory: String) {
        for points in [32, 128, 256, 512] {
            for scale in [1, 2] where points * scale > 32 {
                let pixels = points * scale
                let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
                let renderer = ImageRenderer(content: drawing)
                renderer.scale = CGFloat(pixels) / 1024
                guard let image = renderer.cgImage, image.width == pixels, image.height == pixels,
                      let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                    fail("\(name) failed to render")
                }
                do {
                    try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name))
                } catch {
                    fail("\(name) failed to write: \(error)")
                }
            }
        }
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("icon: \(message)\n".utf8))
        exit(1)
    }

    // MARK: - Drawing

    private static var drawing: some View {
        let edge: CGFloat = 588, s: CGFloat = 4.8
        return tile {
            mochi(s: s, edge: edge)
            ForEach([-1.0, 1.0], id: \.self) { side in
                // A little bigger than Mochi's own, to show at 16 px. Whole, even sizes: on half pixels
                // the eye's lid mask shaves its top flat.
                BuddyEye(width: 88, height: 114, openness: 1)
                    .position(x: 512 + side * 88, y: edge - 83)
                Ellipse().fill(MochiPalette.cheek.opacity(0.45))
                    .frame(width: 15 * s, height: 8 * s)
                    .position(x: 512 + side * 30 * s, y: edge - 5 * s)
            }
            window(width: 712, edge: edge, radius: 52)
            ForEach(0..<3, id: \.self) { i in
                Circle().fill([Palette.close, Palette.minimize, Palette.zoom][i])
                    .frame(width: 30, height: 30)
                    .position(x: 222 + CGFloat(i) * 48, y: edge + 76)
            }
            paws(CGSize(width: 100, height: 74), offset: 218, edge: edge)
            prompt(chevron: CGRect(x: 353, y: 736, width: 80, height: 116), cursor: CGRect(x: 496, y: 832, width: 175, height: 40),
                   lineWidth: 40)
        }
    }

    // MARK: - Pieces

    private enum Palette {
        static let skyTop = Color(red: 0.75, green: 0.89, blue: 0.97)
        static let skyBottom = Color(red: 0.44, green: 0.66, blue: 0.91)
        static let windowTop = Color(red: 0.17, green: 0.18, blue: 0.27)
        static let windowBottom = Color(red: 0.09, green: 0.10, blue: 0.15)
        static let close = Color(red: 1.00, green: 0.37, blue: 0.34)
        static let minimize = Color(red: 1.00, green: 0.74, blue: 0.18)
        static let zoom = Color(red: 0.16, green: 0.78, blue: 0.25)
        static let prompt = Color(red: 0.55, green: 0.94, blue: 0.66)
    }

    /// The standard rounded square of a macOS icon, with transparent margins and a soft shadow.
    private static func tile(@ViewBuilder content: () -> some View) -> some View {
        let size: CGFloat = 824
        let shape = RoundedRectangle(cornerRadius: 185, style: .continuous)
        return ZStack {
            shape.fill(Palette.skyBottom).frame(width: size, height: size)
                .shadow(color: .black.opacity(0.28), radius: 14, y: 10)
            ZStack {
                LinearGradient(colors: [Palette.skyTop, Palette.skyBottom], startPoint: .top, endPoint: .bottom)
                content()
            }
            .frame(width: 1024, height: 1024)
            .mask(shape.frame(width: size, height: size))
        }
        .frame(width: 1024, height: 1024)
    }

    /// Mochi without a face, hidden from just under its cheeks down once the window is drawn over it.
    private static func mochi(s: CGFloat, edge: CGFloat) -> some View {
        MochiBody(pose: Pose(state: .finished, isError: false, s: s, blink: false, celebrating: false, animated: false,
                             showsFace: false, sproutScale: 1.45))
            .frame(width: 160 * s, height: 140 * s)
            .position(x: 512, y: edge - 30 * s)   // canvas y = 100 sits on the window's edge
    }

    /// The terminal window, running off the bottom of the tile.
    private static func window(width: CGFloat, edge: CGFloat, radius: CGFloat) -> some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: radius, topTrailingRadius: radius, style: .continuous)
        let height = 1024 - edge
        return shape
            .fill(LinearGradient(colors: [Palette.windowTop, Palette.windowBottom], startPoint: .top, endPoint: .bottom))
            .overlay(shape.stroke(.white.opacity(0.2), lineWidth: 4))
            .frame(width: width, height: height)
            .shadow(color: .black.opacity(0.25), radius: 14)
            .position(x: 512, y: edge + height / 2)
    }

    /// Two paws holding on to the window's edge.
    private static func paws(_ size: CGSize, offset: CGFloat, edge: CGFloat) -> some View {
        ForEach([-1.0, 1.0], id: \.self) { side in
            Ellipse().fill(MochiPalette.bodyBottom)
                .overlay(Ellipse().stroke(MochiPalette.outline.opacity(0.6), lineWidth: 6))
                .frame(width: size.width, height: size.height)
                .position(x: 512 + side * offset, y: edge + 2)
        }
    }

    /// A shell prompt, ">_"; the chevron's rect is its centre line.
    private static func prompt(chevron r: CGRect, cursor: CGRect, lineWidth: CGFloat) -> some View {
        ZStack {
            Path { path in
                path.move(to: CGPoint(x: r.minX, y: r.minY))
                path.addLine(to: CGPoint(x: r.maxX, y: r.midY))
                path.addLine(to: CGPoint(x: r.minX, y: r.maxY))
            }
            .stroke(Palette.prompt, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
            Capsule().fill(.white)
                .frame(width: cursor.width, height: cursor.height)
                .position(x: cursor.midX, y: cursor.midY)
        }
    }
}
