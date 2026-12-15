//
//  StorageRowDrawing.swift
//  DiskBop
//

import SwiftUI

/// The labels, symbols and size indicator share a single layout pass. The
/// containing SwiftUI row owns the buttons, keyboard focus and accessibility.
struct StorageRowDrawing {
    var context: GraphicsContext
    let size: CGSize

    init(_ context: GraphicsContext, _ size: CGSize) {
        self.context = context
        self.size = size
    }

    mutating func label(
        _ text: String,
        at point: CGPoint,
        width: CGFloat,
        font: Font,
        color: Color,
        alignRight: Bool = false
    ) {
        guard width >= 2 else { return }
        var line = context.resolve(Text(verbatim: text).font(font))
        line.shading = .color(color)
        if alignRight {
            context.draw(line, at: CGPoint(x: point.x + width, y: point.y), anchor: .topTrailing)
        } else {
            context.draw(line, in: CGRect(origin: point, size: CGSize(width: width, height: 17)))
        }
    }

    mutating func icon(
        _ name: String, at left: CGFloat, center: CGFloat, points: CGFloat, color: Color
    ) {
        var icon = context.resolve(Image(systemName: name))
        icon.shading = .color(color)
        let ratio = points / 13
        let box = CGSize(width: icon.size.width * ratio, height: icon.size.height * ratio)
        let origin = CGPoint(x: left - box.width / 2, y: center - box.height / 2)
        context.draw(icon, in: CGRect(origin: origin, size: box))
    }

    func bar(_ track: CGRect, share: Double, tint: Color) {
        let (width, height) = (track.width, track.height)
        guard width > 0 else { return }
        context.fill(Path(roundedRect: track, cornerRadius: height / 2), with: .color(Palette.track))
        guard share > 0 else { return }
        let portion = max(min(height, width), width * min(1, share))
        let fill = CGRect(origin: track.origin, size: CGSize(width: portion, height: height))
        context.fill(Path(roundedRect: fill, cornerRadius: height / 2), with: .color(tint))
    }

    func background(active: Bool, hovered: Bool, focused: Bool = false) {
        guard active || hovered || focused else { return }
        let rect = CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)
        let path = Path(roundedRect: rect, cornerRadius: 6)
        if active || hovered {
            context.fill(path, with: .color(active ? Palette.accentSoft : Palette.chrome))
        }
        if focused { context.stroke(path, with: .color(Palette.accent), lineWidth: 1.5) }
    }
}

/// A real button for pointer, keyboard and VoiceOver. A small repeated icon
/// uses a SwiftUI style to avoid creating an AppKit button in every row.
struct RevealButton: View {
    let reveal: () -> Void

    var body: some View {
        Button(action: reveal) {
            Image(systemName: "arrow.up.forward.app")
        }
        .buttonStyle(RevealStyle())
        .help("Show in Finder")
        .accessibilityLabel("Show in Finder")
    }

    private struct RevealStyle: ButtonStyle {
        @State private var hovering = false

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .foregroundStyle(hovering || configuration.isPressed ? Palette.accent : Palette.inkFaint)
                .opacity(configuration.isPressed ? 0.6 : 1)
                .frame(width: 24, height: 30)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}
