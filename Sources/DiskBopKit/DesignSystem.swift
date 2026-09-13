//
//  DesignSystem.swift
//  DiskBop
//

import SwiftUI

/// The palette and the few shapes every view is built from.
///
/// Colours are defined once here, in both appearances, so nothing in the app
/// hard-codes one. The violet is DiskBop's; everything else is a neutral that
/// stays legible beside it.
/// Taken from the avatar, not invented.
///
/// Every value below was sampled off `img/diskbop-avatar-v1.png` — the violet
/// is the character's own leg, the navy is the backdrop it stands on, the
/// silvers are its platter and the cyan-to-pink run is the iridescence on its
/// rim. A utility whose mascot is a beautiful object should look like it comes
/// from the same place, and the cheapest way to guarantee that is to use the
/// same colours rather than ones that merely go with them.
///
/// `Scripts/sample-avatar.swift` re-reads them if the artwork ever changes.
enum Palette {

    // MARK: - Straight from the artwork

    /// The character's leg: the most saturated colour in the piece, and the
    /// only one strong enough to carry a button.
    static let violet = NSColor(hex: 0x7774E9)
    /// Its arms and feet.
    static let periwinkle = NSColor(hex: 0xB4B5FC)
    /// The rim's iridescence, from its cyan end through pink to the blue
    /// along the bottom. These are the drive tiles.
    static let ice = NSColor(hex: 0xE8FCFF)
    static let blush = NSColor(hex: 0xF4B9F2)
    static let sky = NSColor(hex: 0x8FB9FE)
    /// The backdrop it was drawn on, and its eyes.
    static let midnight = NSColor(hex: 0x111932)
    static let pupil = NSColor(hex: 0x292B42)
    /// Its chassis and platter.
    static let steel = NSColor(hex: 0xDDDBE6)
    static let platter = NSColor(hex: 0xF1F4FE)
    static let shadow = NSColor(hex: 0xC7CCE7)

    /// The drop shadow under the drive pictures, tinted with the backdrop
    /// rather than plain black so it sits in the same light as the artwork.
    static let midnightShadow = Color(nsColor: midnight).opacity(0.22)

    // MARK: - What the interface is built from

    /// Mixed from the sampled colours above rather than picked beside them, so
    /// there is one source for the whole palette and no second list to drift.
    static func lift(_ color: NSColor, _ amount: CGFloat) -> NSColor {
        color.blended(withFraction: amount, of: .white) ?? color
    }

    static func deepen(_ color: NSColor, _ amount: CGFloat) -> NSColor {
        color.blended(withFraction: amount, of: midnight) ?? color
    }

    static let accent = Color(light: violet, dark: lift(violet, 0.32))
    static let accentSoft = Color(light: lift(periwinkle, 0.82), dark: deepen(violet, 0.76))
    static let accentEdge = Color(light: lift(periwinkle, 0.55), dark: deepen(violet, 0.6))

    /// Light: the palest wash of the character's own periwinkle. Dark: the
    /// navy it was drawn against, so the app in dark mode is the avatar's
    /// world rather than a generic grey one.
    static let windowTop = Color(light: lift(periwinkle, 0.66), dark: deepen(midnight, 0.3))
    static let windowBottom = Color(light: lift(periwinkle, 0.84), dark: midnight)

    static let sidebar = Color(light: lift(periwinkle, 0.9), dark: lift(midnight, 0.03))
    static let surface = Color(light: .white, dark: lift(midnight, 0.06))
    static let card = Color(light: .white, dark: lift(midnight, 0.08))
    static let cardEdge = Color(light: lift(steel, 0.45), dark: lift(midnight, 0.16))

    /// The eyes, which is the darkest the artwork ever goes.
    static let ink = Color(light: deepen(pupil, 0.55), dark: lift(platter, 0.55))
    static let inkSoft = Color(light: lift(pupil, 0.34), dark: deepen(platter, 0.34))
    static let inkFaint = Color(light: lift(pupil, 0.56), dark: deepen(platter, 0.54))

    static let track = Color(light: lift(shadow, 0.62), dark: lift(midnight, 0.14))

    /// Status. Green is "keeping up", not "healthy": DiskBop does not grade
    /// anybody's disk.
    ///
    /// **Not for anything beside a file somebody is deciding about.** The
    /// twin hint — "also on your backup drive" — was drawn in this green, and
    /// beside an item queued for the Trash a green sentence is a green light:
    /// it reads as the app agreeing, on the strength of a name and a size, and
    /// sometimes about a disk that is not even plugged in. Those say the same
    /// words in `inkSoft` now, which is what a fact looks like here.
    static let live = Color(light: NSColor(hex: 0x2FAE6B), dark: NSColor(hex: 0x52D394))
    static let resting = Color(light: lift(pupil, 0.62), dark: lift(pupil, 0.32))
    static let warning = Color(light: NSColor(hex: 0xD97C24), dark: NSColor(hex: 0xF0A85C))
}

extension Color {
    /// One colour that knows both appearances, so a view never has to ask
    /// which one it is in.
    init(light: NSColor, dark: NSColor) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
    }
}

extension NSColor {
    /// `0xRRGGBB`, so a value copied out of the artwork stays recognisable as
    /// the value copied out of the artwork.
    convenience init(hex: UInt32) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

extension Font {
    /// Rounded throughout: it is a friendly app about a mundane chore.
    static func display(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }
}

/// The window's backdrop.
struct WindowBackground: View {
    var body: some View {
        LinearGradient(
            colors: [Palette.windowTop, Palette.windowBottom],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .ignoresSafeArea()
    }
}

/// A raised panel. Every grouping in the app is one of these.
struct CardBackground: View {
    var radius: CGFloat = 16
    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Palette.card)
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Palette.cardEdge, lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.05), radius: 10, y: 3)
    }
}

/// How full a disk is. Never red at the far end: a full disk is a fact, not a
/// failure, and colouring it like an alarm is how a utility talks someone into
/// deleting something they wanted.
struct CapacityBar: View {
    var fraction: Double
    var height: CGFloat = 8
    var tint: Color = Palette.accent

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.track)
                Capsule()
                    .fill(LinearGradient(
                        colors: [tint.opacity(0.75), tint],
                        startPoint: .leading,
                        endPoint: .trailing
                    ))
                    .frame(width: max(height, geometry.size.width * fraction))
            }
        }
        .frame(height: height)
        .animation(.easeOut(duration: 0.35), value: fraction)
    }
}

/// The state light beside a disk.
///
/// Static, deliberately. A pulse looks alive and costs a redraw every frame for
/// as long as the window is open — which, for an app that sits there all day
/// watching disks, is the whole window animating forever to say that nothing is
/// happening. A soft ring gives it presence for free.
struct StatusDot: View {
    var color: Color

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .overlay {
                Circle().stroke(color.opacity(0.22), lineWidth: 2.5).scaleEffect(1.45)
            }
    }
}

/// The app's button. A filled one for the action a screen is about, a quiet
/// one for everything else.
struct BopButtonStyle: ButtonStyle {
    enum Emphasis { case filled, soft, quiet }
    var emphasis: Emphasis = .soft

    /// A custom style has to dim itself. SwiftUI does it for the built-in
    /// styles and not for this one, so a disabled button looked exactly as
    /// inviting as one that works.
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.display(13, .medium))
            .foregroundStyle(foreground)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background {
                switch emphasis {
                case .filled:
                    Capsule().fill(Palette.accent)
                case .soft:
                    Capsule().fill(Palette.accentSoft)
                case .quiet:
                    Capsule().strokeBorder(Palette.cardEdge, lineWidth: 1)
                }
            }
            .opacity(isEnabled ? (configuration.isPressed ? 0.72 : 1) : 0.4)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .contentShape(Capsule())
    }

    private var foreground: Color {
        switch emphasis {
        case .filled: .white
        case .soft: Palette.accent
        case .quiet: Palette.inkSoft
        }
    }
}

extension ButtonStyle where Self == BopButtonStyle {
    static var bopFilled: BopButtonStyle { BopButtonStyle(emphasis: .filled) }
    static var bopSoft: BopButtonStyle { BopButtonStyle(emphasis: .soft) }
    static var bopQuiet: BopButtonStyle { BopButtonStyle(emphasis: .quiet) }
}
