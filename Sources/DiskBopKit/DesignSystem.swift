//
//  DesignSystem.swift
//  DiskBop
//

import SwiftUI

enum Palette {
    static let accent = Color(light: NSColor(hex: 0x0865BC), dark: NSColor(hex: 0x69B5FF))
    static let accentSoft = Color(light: NSColor(hex: 0xE6F1FC), dark: NSColor(hex: 0x203D58))
    static let accentEdge = Color(light: NSColor(hex: 0xB6D3EC), dark: NSColor(hex: 0x395A78))
    static let windowTop = Color(light: NSColor(hex: 0xFFFFFF), dark: NSColor(hex: 0x1E1F21))
    static let windowBottom = Color(light: NSColor(hex: 0xFFFFFF), dark: NSColor(hex: 0x1E1F21))
    static let sidebar = Color(light: NSColor(hex: 0xF3F4F6), dark: NSColor(hex: 0x27282A))
    static let surface = Color(light: NSColor(hex: 0xFFFFFF), dark: NSColor(hex: 0x1E1F21))
    static let chrome = Color(light: NSColor(hex: 0xF7F8F9), dark: NSColor(hex: 0x262729))
    static let card = Color(light: NSColor(hex: 0xFFFFFF), dark: NSColor(hex: 0x28292B))
    static let cardEdge = Color(light: NSColor(hex: 0xDFE2E6), dark: NSColor(hex: 0x414347))
    static let ink = Color(light: NSColor(hex: 0x1C2025), dark: NSColor(hex: 0xF4F5F7))
    static let inkSoft = Color(light: NSColor(hex: 0x525A65), dark: NSColor(hex: 0xC0C5CC))
    static let inkFaint = Color(light: NSColor(hex: 0x67717C), dark: NSColor(hex: 0xA0A8B1))
    static let track = Color(light: NSColor(hex: 0xE9ECF0), dark: NSColor(hex: 0x3D4045))
    static let live = Color(light: NSColor(hex: 0x228455), dark: NSColor(hex: 0x57CD94))
    static let resting = Color(light: NSColor(hex: 0x9099A4), dark: NSColor(hex: 0x8F98A2))
    static let warning = Color(light: NSColor(hex: 0xA2550B), dark: NSColor(hex: 0xF0A85C))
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
    static func display(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight)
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
    var radius: CGFloat = 10
    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Palette.card)
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Palette.cardEdge, lineWidth: 1)
            }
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
                    .fill(tint)
                    .frame(width: geometry.size.width * min(max(fraction, 0), 1))
            }
        }
        .frame(height: height)
        .animation(.easeOut(duration: 0.35), value: fraction)
    }
}

/// The tick beside a row.
///
/// Drawn rather than `.checkbox`, and the reason is measured: AppKit's
/// checkbox is an `NSButton` bridged into SwiftUI, and one per row is sixty
/// per cent of what a file list costs to put on screen — 107 ms became 45 for
/// forty rows, which is the difference between a click landing and a click
/// lagging. It stays a `Toggle`, so it is still announced as a checkbox and
/// still works from the keyboard; only the drawing changes.
///
/// `BrowsingTests.rowCost` is the measurement, and it fails if a row goes
/// back over its budget.
struct TickBox: ToggleStyle {

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 0) {
            Image(systemName: configuration.isOn ? "checkmark.square.fill" : "square")
                .font(.system(size: 15, weight: configuration.isOn ? .semibold : .regular))
                .foregroundStyle(configuration.isOn ? Palette.accent : Palette.inkFaint)
                .frame(width: 17, height: 17)
            // Carried so VoiceOver has a name for the tick, and given no room
            // so nothing draws it. A drawn control is invisible to VoiceOver
            // until it says what it is, and the built-in style does that for
            // itself — which is exactly the sort of thing a custom one quietly
            // drops. `labelsHidden()` cannot help: it is an instruction to the
            // style, and this is the style.
            configuration.label
                .frame(width: 0, height: 0)
                .clipped()
                .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .onTapGesture { configuration.isOn.toggle() }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(configuration.isOn ? [.isButton, .isSelected] : .isButton)
        .accessibilityValue(configuration.isOn ? "Chosen" : "Not chosen")
        .accessibilityAction { configuration.isOn.toggle() }
    }
}

extension ToggleStyle where Self == TickBox {
    static var tickBox: TickBox { TickBox() }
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
            .frame(width: 7, height: 7)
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
            .font(.display(12.5, .medium))
            .foregroundStyle(foreground)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background {
                let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
                switch emphasis {
                case .filled:
                    shape.fill(Color(nsColor: NSColor(hex: 0x0865BC)))
                case .soft:
                    shape.fill(Palette.accentSoft)
                case .quiet:
                    shape.fill(Palette.ink.opacity(0.055))
                }
            }
            .opacity(isEnabled ? (configuration.isPressed ? 0.72 : 1) : 0.4)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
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
