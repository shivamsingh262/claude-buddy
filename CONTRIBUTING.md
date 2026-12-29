# Contributing to Claude Buddy

## Build

```sh
scripts/build.sh             # build build/ClaudeBuddy.app
scripts/build.sh --run       # build, then (re)launch from build/
scripts/build.sh --install   # build, copy to ~/Applications/ClaudeBuddy.app and launch it
```

Only the Command Line Tools are needed; see "Why the build script is unusual" in the [README](README.md#build-and-run). The compiler output goes to `.build/last-build.log`.

**Launch at Login** points at `~/Applications/ClaudeBuddy.app`, so a plain build (or `--run`) doesn't change the copy that starts when you log in. Run `scripts/build.sh --install` to update it. Both `--run` and `--install` quit the running app first.

## Test

```sh
scripts/test.sh
```

runs the test suite. For anything you can see, also check the snapshots (below): they're the regression check for drawing changes. Refactors that shouldn't change how anything looks should leave every snapshot PNG byte-for-byte identical.

To try the app without Claude Code, `scripts/fake-events.sh` sends hook events to a running buddy (see [Testing without Claude Code](README.md#testing-without-claude-code)).

## Snapshots

```sh
scripts/build.sh
build/ClaudeBuddy.app/Contents/MacOS/ClaudeBuddy --snapshot /tmp/buddy-snapshots
```

renders, without opening a window (see `Sources/ClaudeBuddy/Debug/Snapshot.swift`):

| File | What |
|---|---|
| `buddies.png` | every buddy in every state: idle, working, done, needs you, error (on light; Puff, being white, on dark) |
| `mochi-states.png` | Mochi's states on light and on dark, and the working pose at each size |
| `icons.png` | the menu bar template icons at 4× |
| `picker.png` | the Buddy ▸ picker, light and dark |
| `minis.png` | mini clones beside a working buddy |
| `session-list.png` | the hover list, light and dark, with a buddy-run job and CI badges |
| `signals.png` | every buddy resting on a usage limit, and the hover list with a limit, long-running tools and todo progress |
| `settings.png` | the Settings window, each tab, light and dark |
| `conditions.png` | the Mac condition props (keeping awake, low battery, offline, hot) on a few buddies, light and dark, *Oops! · offline* and the faded buddy of a call |
| `usage.png` | the context gauge and cost coin on several buddies and sizes, and the session list with context and cost |

It exits with status 1, naming the buddy and state, if any buddy's body draws nothing (or almost nothing) in some state, its menu bar icon is empty, or a sheet fails to render or write. CI runs it on every push, so a buddy that stops drawing fails the build, and uploads the PNGs as the `buddy-snapshots` artifact.

`scripts/gallery.sh` builds the app and redraws `docs/gallery.png`, the README's grid of every buddy in every state (`ClaudeBuddy --gallery <file>`). Installed packs are drawn too, so run it from a checkout without any before committing the image.

`scripts/icon.sh` builds the app and redraws `Resources/AppIcon.icns` from Mochi's own drawing code (`Sources/ClaudeBuddy/Debug/AppIcon.swift`, `ClaudeBuddy --icon <dir.iconset>`). Run it after changing how Mochi looks, and commit the new icon. The 16 and 32 pixel images are left out on purpose: macOS 27 would put them inside a dark tile.

Snapshots draw the static poses: the waving arm (raised), the glow, the "z" and the typing dots are drawn by SwiftUI stand-ins, since live they're Core Animation layers (`Window/BuddyEffects.swift`). To compare before and after a change, render into two folders and diff them (`cmp`, or `md5` the files).

## Adding a buddy

Each buddy is one Swift file, `Sources/ClaudeBuddy/Character/Buddies/<Name>Body.swift`, plus one line in `BuddyCharacter`. Copy a buddy close to the one you want (Sherlock shows the full set of conventions) and work from there. The first six buddies (Mochi to Inky) predate this layout: their specs are in `BuddyCharacter.swift` and their icons in `App/BuddyIcons.swift`.

To start, scaffold one:

```sh
scripts/new-buddy.sh Fizz               # Character/Buddies/FizzBody.swift, added to BuddyCharacter.builtIn
scripts/new-buddy.sh Fizz --pack mine   # Packs/mine/FizzBody.swift, listed in the pack's BuddyPack subclass
```

It writes a small working buddy (a round blob with a palette, spec, body and menu bar icon, following the steps below) and registers it, so it builds and shows up in the picker straight away. The name becomes the type prefix (`FizzBody`, `FizzPalette`) and, with a lowercase first letter, the id (`fizz`). In a pack that already has a `BuddyPack` subclass, it prints the line to add there instead of editing it. Then draw your buddy over the template.

Only original characters go in this repository. A buddy of a character someone else owns (from a film, comic, game or TV show) goes in a [buddy pack](Sources/ClaudeBuddy/Packs/README.md) instead; it's written the same way, and registered in the pack rather than in step 6.

### 1. The canvas

Everything is drawn on a **160×140 unit canvas** and scaled by `pose.s` (`height / 140`), so the buddy stays vector-crisp at every size. The buddy stands on the ground at **y ≈ 134**, roughly centred on x = 80; leave the top-right corner fairly clear, since the "z", typing dots and badge go there.

- `.unit(x, y, w, h, s, rotation:)` (in `MochiParts.swift`) places a view by its centre and size in canvas units. Use it for ellipses, capsules and props.
- For outlines, write a `Shape` with a `Part` enum (see `SherlockShape`) and give it the whole canvas, so its coordinates match the body's. In `path(in r:)` use the shared mappings from `MochiParts.swift`:
  - `let p = r.canvasPoint`: `p(x, y)` is the canvas point (x, y), for shapes that fill the canvas;
  - `let u = r.unitPoint`: `u(x, y)` takes fractions of the rect ((0, 0) top-left, (1, 1) bottom-right), for small shapes drawn in their own frame.

  Write a local mapping only when it really does something else (mirroring, widening a hem, swinging a wing).
- Give the buddy its own palette enum (`enum SherlockPalette { … }`) at the top of the file, and alias it inside the body (`private typealias P = SherlockPalette`).

### 2. The spec

The `CharacterSpec` says what the buddy is and where the shared machinery draws on it:

```swift
extension CharacterSpec {
    static let sherlock = CharacterSpec(
        name: "Sherlock Holmes", body: SherlockBody.self, icon: BuddyIcons.drawSherlock,
        leftEye: CGPoint(x: 67, y: 75), rightEye: CGPoint(x: 93, y: 75), eyeSize: CGSize(width: 10, height: 13),
        ink: SherlockPalette.eye,
        mouth: nil,   // nil when the body draws its own mouth
        zAnchor: …, dotsAnchor: …, badgeAnchor: …,
        arm: ArmSpec(…))
}
```

- `name` is shown in the picker's tooltip and tile (the first name is used when the full name doesn't fit).
- `body` is the body view type, `icon` the function that draws its menu bar icon.
- Eyes, cheeks and mouth are drawn by `BuddyFace` from the spec. A body with a face of its own (a wink, a crooked mouth) sets `mouth: nil` and draws the parts itself.
- `zAnchor`, `dotsAnchor` and `badgeAnchor` place the sleepy "z", the typing dots and the red badge.
- `workingMotion` (`.breathe` or `.peck`) and `statusLight` are optional.

### 3. The body

```swift
struct SherlockBody: BuddyBody {
    let pose: Pose
    private let spec = CharacterSpec.sherlock
    private typealias P = SherlockPalette

    var body: some View {
        let s = pose.s
        ZStack {
            …
            BuddyFace(spec: spec, pose: pose)
        }
    }
}
```

`BuddyBody` is just a `View` with `init(pose:)`. The `Pose` gives the `state` (`.idle`, `.working`, `.finished`, `.attention`), `isError`, the scale `s`, `blink` and `celebrating`. Give each state its own touch (see the README's buddy table): dozing, a working prop, a celebration, and something that reads as "needs you" or "oops". Keep the body a pure function of the pose; looping motion (breathing, hops, waving) is Core Animation and is applied for you.

### 4. Arms and the waving hand

`ArmSpec` describes the arm (or wing) that is raised to celebrate and that waves for attention. Its `size` is in canvas units, hinged at the bottom (the shoulder), and the arm points straight up at angle 0; `raisedAngle` tilts it outwards when raised, `waveFrom`/`waveTo` are the wave's range in degrees.

- **Celebrating and in snapshots**, the raised arms are SwiftUI. By default `RaisedArms` draws them as plain rounded bars in `fill`/`stroke`. To draw a real sleeve, check `pose.arm(left:spec:)` in the body: `.rest` means draw the arm hanging at the side, `.raised(angle)` means draw it raised, `.hidden` means leave it out.
- **Live, while it needs you**, `BuddyEffects` draws the waving right arm as a Core Animation layer from the `ArmSpec` alone: the rounded bar, plus
  - `hand: .round(fill:stroke:)` for a 10-unit round hand (a glove, a fist) centred 2 units past the end of the arm, or `.claw` for a pincer (a robot's claw);
  - `cuff:` for a darker 3.5-unit band ending 4.6 units short of the end of the arm, like a jacket or glove cuff;
  - `wavesInFront: true` when the body would hide the arm (a cape, big hair, a helmet flare).

  So that the snapshot matches the live wave, raised arms drawn by the body put the same hand in the same place: a 10×10 hand at `reach = arm.size.height + 2` along the arm (see `raisedHands` in `SherlockBody`), and the same cuff band.
- `raisesArmsToCelebrate: false` keeps the arms down when done; `drawsOwnArms: true` keeps `RaisedArms` out entirely (Prickle).

### 5. The menu bar icon

Write `static func drawYourBuddy(_ cg: CGContext)` in an `extension BuddyIcons` at the end of the buddy's file. It draws an 18 pt template silhouette in black on a flipped context (y grows downwards); punch out the eyes with `BuddyIcons.eyes(…)` (blend mode `.clear`). It must still read at menu bar size, so favour one bold, recognisable outline over detail.

### 6. Register it

Add a `BuddyCharacter` for it and put it in `builtIn`:

```swift
static let sherlock = Self(id: "sherlock", spec: .sherlock)

static let builtIn: [Self] = [.mochi, …, .sherlock]
```

The id is saved in the user's settings, so never change an existing buddy's id. Its position in `builtIn` is its position in the picker; pack buddies come after the built-in ones.

### 7. Check it and list it

- Render the snapshots and look at your buddy's row in `buddies.png` in every state, its icon in `icons.png` and its tile in `picker.png` (light and dark). The buddy floats over whatever is on your desktop, so check it on a dark background too: temporarily point the background in `Snapshot.writeCharacters` (or `BuddyScene`'s default character in `mochi-states.png`) at your buddy, and make sure dark outlines don't vanish.
- Run the app (`scripts/build.sh --run`), pick the buddy, and use `scripts/fake-events.sh` to see the live motion, the waving arm and the hand at the end of it.
- Add a row to the buddy table in the [README](README.md#pick-your-buddy): its look and its own touches, its id to the list under [Configuration](README.md#configuration), and run `scripts/gallery.sh` to add it to the gallery.

## Releasing

Pushing a `v*` tag (e.g. `v1.2.0`) runs `.github/workflows/release.yml`: a universal build (`UNIVERSAL=1 scripts/build.sh`, arm64 and x86_64 joined with `lipo`), the tests, `scripts/package-release.sh <tag>`, and a GitHub release with the zip. A tag with a `-` (`v1.3.0-beta.1`) makes a pre-release, which the in-app update check (GitHub's `releases/latest`) skips. The run's summary has the zip's sha256 and the filled-in [Homebrew cask](packaging/homebrew/README.md).

To try the packaging locally: `UNIVERSAL=1 scripts/build.sh && scripts/package-release.sh 0.0.0-test`, then `lipo -info build/release/*/ClaudeBuddy.app/Contents/MacOS/ClaudeBuddy`.

The app is signed ad hoc unless these repository secrets (Settings › Secrets and variables › Actions) are set. With the first three, it's signed with your Developer ID, with the hardened runtime and `Resources/ClaudeBuddy.entitlements` (which allows the Apple events for click-to-focus); with all six, it's also notarized and the ticket stapled, so it opens without a Gatekeeper warning.

| Secret | What |
|---|---|
| `MACOS_CERTIFICATE` | your **Developer ID Application** certificate and private key, exported from Keychain Access as a `.p12`, base64-encoded (`base64 -i cert.p12 \| pbcopy`) |
| `MACOS_CERTIFICATE_PASSWORD` | the password you gave the `.p12` |
| `MACOS_SIGNING_IDENTITY` | the identity's name, e.g. `Developer ID Application: Your Name (TEAMID)` (`security find-identity -v -p codesigning`) |
| `NOTARY_APPLE_ID` | the Apple ID of your developer account |
| `NOTARY_PASSWORD` | an [app-specific password](https://support.apple.com/102654) for that Apple ID |
| `NOTARY_TEAM_ID` | your 10-character Team ID |

`package-release.sh` reads the same values from `SIGN_IDENTITY`, `NOTARY_APPLE_ID`, `NOTARY_PASSWORD` and `NOTARY_TEAM_ID` in the environment, so you can sign and notarize locally too.

The update check asks the repository named in the app's Info.plist (`ClaudeBuddyRepository`), which `build.sh` takes from the `origin` remote when it's on GitHub (in Actions, from `GITHUB_REPOSITORY`). A build without one simply has no update menu items.

## Commits

Commit messages are a single plain sentence in the imperative or descriptive voice, saying what changed for the user, with no type prefix: "Add Sherlock Holmes buddy", "Buddy picker: six columns, and first names when a full name doesn't fit a tile". A new buddy is developed on a `buddy/<name>` branch and merged.
