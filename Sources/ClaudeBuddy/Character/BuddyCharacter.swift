import SwiftUI

/// A buddy you can pick from the menu. Each one is drawn on the same 160×140 unit canvas,
/// standing on the ground at y ≈ 134, and shares the face, motion, bubble and effects machinery.
/// The built-in buddies are below; more come from buddy packs (`BuddyPack`).
struct BuddyCharacter: Identifiable, Hashable {
    /// Saved in the user's settings, so never change an existing buddy's id.
    let id: String
    /// Everything else (name, body, icon, face and arm placement), defined next to the buddy's body.
    let spec: CharacterSpec

    var displayName: String { spec.name }

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    static let mochi = Self(id: "mochi", spec: .mochi)
    static let bolt = Self(id: "bolt", spec: .bolt)
    static let puff = Self(id: "puff", spec: .puff)
    static let prickle = Self(id: "prickle", spec: .prickle)
    static let pip = Self(id: "pip", spec: .pip)
    static let inky = Self(id: "inky", spec: .inky)
    static let sherlock = Self(id: "sherlock", spec: .sherlock)
    static let swirl = Self(id: "swirl", spec: .swirl)

    static let builtIn: [Self] = [.mochi, .bolt, .puff, .prickle, .pip, .inky, .sherlock, .swirl]

    /// Every buddy, in picker order: the built-in ones, then each pack's, packs sorted by name.
    /// A pack buddy whose id is already taken is left out.
    static let allCases: [Self] = {
        var seen = Set<String>()
        return (builtIn + BuddyPack.all.flatMap { $0.buddies }).filter { seen.insert($0.id).inserted }
    }()

    init(id: String, spec: CharacterSpec) {
        self.id = id
        self.spec = spec
    }

    /// The buddy with this id, or nil if no built-in buddy or installed pack has it.
    init?(id: String) {
        guard let character = Self.allCases.first(where: { $0.id == id }) else { return nil }
        self = character
    }
}

/// A buddy pack: extra buddies compiled into the app from `Sources/ClaudeBuddy/Packs/`, kept out of
/// this repository (see the README there). A pack subclasses `BuddyPack` and overrides `buddies`;
/// the app finds every subclass at launch, so nothing else needs registering.
class BuddyPack: NSObject {
    class var buddies: [BuddyCharacter] { [] }

    /// Every pack compiled in, sorted by class name.
    static let all: [BuddyPack.Type] = {
        var count: UInt32 = 0
        guard let classes = objc_copyClassList(&count) else { return [] }
        defer { free(UnsafeMutableRawPointer(classes)) }
        return UnsafeBufferPointer(start: classes, count: Int(count))
            .filter { class_getSuperclass($0) == BuddyPack.self }
            .compactMap { $0 as? BuddyPack.Type }
            .sorted { NSStringFromClass($0) < NSStringFromClass($1) }
    }()
}

/// A buddy's body view, built fresh for every frame from its pose.
protocol BuddyBody: View {
    init(pose: Pose)
}

/// Everything that defines a buddy: its name, body and menu icon, and where the shared features
/// (face, arms, effects) go, in canvas units.
struct CharacterSpec {
    /// Shown in the picker's tooltip and tiles.
    var name: String
    var body: any BuddyBody.Type
    /// Draws the 18 pt menu bar template icon (see `BuddyIcons`).
    var icon: @MainActor (CGContext) -> Void

    var leftEye: CGPoint
    var rightEye: CGPoint
    var eyeSize: CGSize
    var ink = MochiPalette.ink
    var cheeks: (CGPoint, CGPoint)?
    var cheekColor = MochiPalette.cheek
    /// Translucent pink turns muddy on darker bodies (Prickle), so those use a more solid blush.
    var cheekOpacity: Double = 0.45
    /// nil when the character draws its own mouth (Pip's beak).
    var mouth: CGPoint?
    var mouthScale: CGFloat = 1

    var zAnchor: CGPoint
    var dotsAnchor: CGPoint
    var badgeAnchor: CGPoint

    var arm: ArmSpec?
    /// False when the arms are already up (Prickle) and shouldn't rise to celebrate.
    var raisesArmsToCelebrate = true
    /// True when the body draws its arms in every pose (Prickle's L-shaped arms), so the shared
    /// RaisedArms view stays out of it.
    var drawsOwnArms = false
    var workingMotion: WorkingMotion = .breathe
    /// A small light that shows the state (Bolt's antenna), lit by BuddyEffects.
    var statusLight: StatusLight?

    enum WorkingMotion { case breathe, peck }

    struct StatusLight {
        var center: CGPoint
        var diameter: CGFloat
    }
}

/// A raisable arm (or wing): drawn by SwiftUI when raised to celebrate, and by Core Animation
/// (`BuddyEffects`) while waving for attention.
struct ArmSpec {
    var size: CGSize
    var leftShoulder: CGPoint
    var rightShoulder: CGPoint
    var fill: Color
    var stroke: Color
    var raisedAngle: Double = 38
    var waveFrom: Double
    var waveTo: Double
    var waveDuration: Double = 0.3
    /// True when the body would hide the arm while it waves (Sherlock's cape,
    /// big hair), so BuddyEffects draws the waving arm in front of the body.
    var wavesInFront = false
    /// What the live waving arm ends in, since BuddyEffects draws it on its own: nothing, a round
    /// hand, or a pincer claw (for a robot). Bodies draw their own hands on arms raised in SwiftUI.
    var hand: Hand = .none
    /// A darker band near the end of the waving sleeve, like a jacket cuff.
    var cuff: Color?

    enum Hand {
        case none
        case round(fill: Color, stroke: Color)
        case claw(fill: Color, stroke: Color)
    }
}

/// Everything a character body needs to draw one frame.
struct Pose {
    let state: BuddyState
    let isError: Bool
    let s: CGFloat
    let blink: Bool
    let celebrating: Bool
    let animated: Bool
    /// The app icon draws Mochi's face itself, and enlarges the sprout so it survives small sizes (`AppIcon`).
    var showsFace = true
    var sproutScale: CGFloat = 1

    enum Arm: Equatable { case rest, raised(Double), hidden }

    func arm(left: Bool, spec: CharacterSpec) -> Arm {
        guard let arm = spec.arm else { return .rest }
        if !left && state == .attention {
            // Live, BuddyEffects waves this arm; in snapshots draw it raised.
            return animated ? .hidden : .raised(arm.raisedAngle)
        }
        if celebrating && spec.raisesArmsToCelebrate { return .raised(arm.raisedAngle) }
        return .rest
    }
}

extension CharacterSpec {
    static let mochi = CharacterSpec(
        name: "Mochi the dumpling", body: MochiBody.self, icon: BuddyIcons.drawMochi,
        leftEye: CGPoint(x: 63, y: 88), rightEye: CGPoint(x: 97, y: 88), eyeSize: CGSize(width: 15, height: 19),
        cheeks: (CGPoint(x: 46, y: 102), CGPoint(x: 114, y: 102)),
        mouth: CGPoint(x: 80, y: 104),
        zAnchor: CGPoint(x: 122, y: 44), dotsAnchor: CGPoint(x: 138, y: 40), badgeAnchor: CGPoint(x: 127, y: 46),
        arm: ArmSpec(size: CGSize(width: 13, height: 26),
                     leftShoulder: CGPoint(x: 31, y: 100), rightShoulder: CGPoint(x: 129, y: 100),
                     fill: MochiPalette.bodyBottom, stroke: MochiPalette.outline.opacity(0.35),
                     waveFrom: 22, waveTo: 58))

    static let bolt = CharacterSpec(
        name: "Bolt the robot", body: BoltBody.self, icon: BuddyIcons.drawBolt,
        leftEye: CGPoint(x: 65, y: 81), rightEye: CGPoint(x: 95, y: 81), eyeSize: CGSize(width: 12, height: 15),
        ink: BoltPalette.glow,
        mouth: CGPoint(x: 80, y: 97), mouthScale: 0.9,
        zAnchor: CGPoint(x: 118, y: 36), dotsAnchor: CGPoint(x: 140, y: 42), badgeAnchor: CGPoint(x: 126, y: 48),
        arm: ArmSpec(size: CGSize(width: 10, height: 26),
                     leftShoulder: CGPoint(x: 35, y: 100), rightShoulder: CGPoint(x: 125, y: 100),
                     fill: BoltPalette.steelDark, stroke: BoltPalette.outline,
                     waveFrom: 15, waveTo: 55, waveDuration: 0.25),
        statusLight: StatusLight(center: CGPoint(x: 80, y: 25), diameter: 9))

    static let puff = CharacterSpec(
        name: "Puff the cloud", body: PuffBody.self, icon: BuddyIcons.drawPuff,
        leftEye: CGPoint(x: 65, y: 94), rightEye: CGPoint(x: 95, y: 94), eyeSize: CGSize(width: 13, height: 16),
        ink: PuffPalette.ink,
        cheeks: (CGPoint(x: 50, y: 106), CGPoint(x: 110, y: 106)),
        mouth: CGPoint(x: 80, y: 108), mouthScale: 0.9,
        zAnchor: CGPoint(x: 126, y: 44), dotsAnchor: CGPoint(x: 140, y: 46), badgeAnchor: CGPoint(x: 124, y: 54),
        arm: ArmSpec(size: CGSize(width: 15, height: 20),
                     leftShoulder: CGPoint(x: 34, y: 108), rightShoulder: CGPoint(x: 126, y: 108),
                     fill: .white, stroke: PuffPalette.outline,
                     waveFrom: 20, waveTo: 60, waveDuration: 0.35))

    static let prickle = CharacterSpec(
        name: "Prickle the cactus", body: PrickleBody.self, icon: BuddyIcons.drawPrickle,
        leftEye: CGPoint(x: 70, y: 70), rightEye: CGPoint(x: 90, y: 70), eyeSize: CGSize(width: 10, height: 13),
        cheeks: (CGPoint(x: 62, y: 82), CGPoint(x: 98, y: 82)),
        cheekColor: Color(red: 1.0, green: 0.62, blue: 0.70), cheekOpacity: 0.85,
        mouth: CGPoint(x: 80, y: 83), mouthScale: 0.8,
        zAnchor: CGPoint(x: 112, y: 36), dotsAnchor: CGPoint(x: 132, y: 48), badgeAnchor: CGPoint(x: 108, y: 44),
        // Only the wave timing and angles are used; the arm's shape is CactusArm.
        arm: ArmSpec(size: .zero, leftShoulder: CactusArm.pivot(right: false), rightShoulder: CactusArm.pivot(right: true),
                     fill: PricklePalette.green, stroke: PricklePalette.outline,
                     raisedAngle: 18, waveFrom: -8, waveTo: 22, waveDuration: 0.38),
        raisesArmsToCelebrate: false, drawsOwnArms: true)

    static let pip = CharacterSpec(
        name: "Pip the chick", body: PipBody.self, icon: BuddyIcons.drawPip,
        leftEye: CGPoint(x: 64, y: 82), rightEye: CGPoint(x: 96, y: 82), eyeSize: CGSize(width: 12, height: 15),
        ink: PipPalette.ink,
        cheeks: (CGPoint(x: 50, y: 97), CGPoint(x: 110, y: 97)), cheekColor: PipPalette.cheek,
        mouth: nil,
        zAnchor: CGPoint(x: 120, y: 42), dotsAnchor: CGPoint(x: 140, y: 46), badgeAnchor: CGPoint(x: 124, y: 52),
        arm: ArmSpec(size: CGSize(width: 14, height: 26),
                     leftShoulder: CGPoint(x: 36, y: 100), rightShoulder: CGPoint(x: 124, y: 100),
                     fill: PipPalette.wing, stroke: PipPalette.outline,
                     raisedAngle: 45, waveFrom: 15, waveTo: 60, waveDuration: 0.16),
        workingMotion: .peck)

    static let inky = CharacterSpec(
        name: "Inky the octopus", body: InkyBody.self, icon: BuddyIcons.drawInky,
        leftEye: CGPoint(x: 64, y: 78), rightEye: CGPoint(x: 96, y: 78), eyeSize: CGSize(width: 13, height: 16),
        ink: InkyPalette.ink,
        cheeks: (CGPoint(x: 50, y: 90), CGPoint(x: 110, y: 90)), cheekColor: InkyPalette.cheek, cheekOpacity: 0.7,
        mouth: CGPoint(x: 80, y: 93), mouthScale: 0.9,
        zAnchor: CGPoint(x: 120, y: 38), dotsAnchor: CGPoint(x: 140, y: 40), badgeAnchor: CGPoint(x: 124, y: 46),
        // The outer tentacles: raised to celebrate, the right one waves.
        arm: ArmSpec(size: CGSize(width: 12, height: 28),
                     leftShoulder: CGPoint(x: 42, y: 102), rightShoulder: CGPoint(x: 118, y: 102),
                     fill: InkyPalette.tentacle, stroke: InkyPalette.outline.opacity(0.5),
                     raisedAngle: 40, waveFrom: 20, waveTo: 60, waveDuration: 0.3))
}

// MARK: - Shared pieces

/// Eyes, brows, cheeks and mouth, placed by the character's spec.
struct BuddyFace: View {
    let spec: CharacterSpec
    let pose: Pose

    var body: some View {
        let s = pose.s
        let state = pose.state
        let openness: CGFloat = pose.blink ? 0.08 : Self.eyeOpenness(state)
        let eyeScale: CGFloat = state == .attention ? 1.12 : 1
        let w = spec.eyeSize.width * s * eyeScale, h = spec.eyeSize.height * s * eyeScale
        let look = state == .working ? CGSize(width: spec.eyeSize.width * 0.17, height: 2) : .zero
        let eyes = [spec.leftEye, spec.rightEye]
        ZStack {
            ForEach(0..<2, id: \.self) { i in
                BuddyEye(width: w, height: h, openness: openness, happy: state == .finished, color: spec.ink)
                    .position(x: (eyes[i].x + look.width) * s, y: (eyes[i].y + look.height) * s)
            }
            if state == .attention {
                ForEach(0..<2, id: \.self) { i in
                    Capsule().fill(spec.ink)
                        .unit(eyes[i].x + (i == 0 ? -2 : 2), eyes[i].y - spec.eyeSize.height * 0.9,
                              spec.eyeSize.width * 0.75, 2.6, s, rotation: i == 0 ? -12 : 12)
                }
            }
            if let (left, right) = spec.cheeks {
                ForEach([left, right].indices, id: \.self) { i in
                    Ellipse().fill(spec.cheekColor.opacity(spec.cheekOpacity * (state == .idle ? 0.67 : 1)))
                        .unit([left, right][i].x, [left, right][i].y,
                              spec.eyeSize.width * 1.13, spec.eyeSize.height * 0.47, s)
                }
            }
            if let mouth = spec.mouth {
                BuddyMouth(style: Self.mouthStyle(state), s: s * spec.mouthScale, color: spec.ink)
                    .position(x: mouth.x * s, y: mouth.y * s)
            }
        }
    }

    static func eyeOpenness(_ state: BuddyState) -> CGFloat {
        switch state {
        case .idle: 0.38
        case .working: 0.8
        case .finished, .attention: 1
        }
    }

    static func mouthStyle(_ state: BuddyState) -> BuddyMouth.Style {
        switch state {
        case .idle: .sleepy
        case .working: .focused
        case .finished: .joy
        case .attention: .surprised
        }
    }
}

/// Raised arms, hinged at the shoulder; drawn behind the body.
struct RaisedArms: View {
    let spec: CharacterSpec
    let pose: Pose

    var body: some View {
        if let arm = spec.arm, !spec.drawsOwnArms {
            ForEach([true, false], id: \.self) { left in
                if case .raised(let angle) = pose.arm(left: left, spec: spec) {
                    let shoulder = left ? arm.leftShoulder : arm.rightShoulder
                    let shape = RoundedRectangle(cornerRadius: min(arm.size.width, arm.size.height) / 2 * pose.s)
                    shape.fill(arm.fill)
                        .overlay(shape.stroke(arm.stroke, lineWidth: 1.2 * pose.s))
                        .frame(width: arm.size.width * pose.s, height: arm.size.height * pose.s)
                        .rotationEffect(.degrees(left ? -angle : angle), anchor: .bottom)
                        .position(x: shoulder.x * pose.s, y: (shoulder.y - arm.size.height / 2) * pose.s)
                }
            }
        }
    }
}
