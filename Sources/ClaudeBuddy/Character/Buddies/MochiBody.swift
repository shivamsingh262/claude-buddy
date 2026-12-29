import SwiftUI

/// Mochi: an apricot dumpling with a sprout.
struct MochiBody: BuddyBody {
    let pose: Pose
    private let spec = CharacterSpec.mochi
    private typealias P = MochiPalette

    var body: some View {
        let s = pose.s
        ZStack {
            ForEach([true, false], id: \.self) { left in
                if pose.arm(left: left, spec: spec) == .rest {
                    Ellipse()
                        .fill(P.bodyBottom)
                        .overlay(Ellipse().stroke(P.outline.opacity(0.35), lineWidth: 1.2 * s))
                        .unit(left ? 27 : 133, 114, 16, 13, s, rotation: left ? 25 : -25)
                }
            }

            DumplingShape()
                .fill(LinearGradient(colors: [P.bodyTop, P.bodyBottom], startPoint: .top, endPoint: .bottom))
                .overlay(DumplingShape().stroke(P.outline.opacity(0.35), lineWidth: 1.2 * s))
                .unit(80, 86, 112, 96, s)
            Ellipse()
                .fill(RadialGradient(colors: [.white.opacity(0.75), .white.opacity(0)],
                                     center: .center, startRadius: 0, endRadius: 15 * s))
                .unit(56, 58, 30, 18, s, rotation: -30)

            sprout
            if pose.showsFace { BuddyFace(spec: spec, pose: pose) }
        }
    }

    private var sprout: some View {
        let s = pose.s
        let leaf = LinearGradient(colors: [P.leafLight, P.leafDark], startPoint: .top, endPoint: .bottom)
        let tilt: Double = pose.state == .idle ? -14 : (pose.state == .attention ? -6 : 0)
        return ZStack {
            StemShape()
                .stroke(P.leafDark, style: StrokeStyle(lineWidth: 2.6 * s, lineCap: .round))
                .unit(80, 33, 8, 16, s)
            LeafShape().fill(leaf).unit(73, 25, 15, 8, s, rotation: -28)
            LeafShape().fill(leaf).unit(88, 23, 17, 9, s, rotation: 22)
        }
        .rotationEffect(.degrees(tilt), anchor: UnitPoint(x: 0.5, y: 41.0 / 140))
        .scaleEffect(pose.sproutScale, anchor: UnitPoint(x: 0.5, y: 41.0 / 140))
    }
}
