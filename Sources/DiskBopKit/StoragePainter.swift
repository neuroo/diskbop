//
//  StoragePainter.swift
//  DiskBop
//

import SwiftUI

/// A fixed-height row has room for two lines and a size bar. Limit text to
/// the row's geometry, keeping the extensions of long filenames visible.
@MainActor
struct StoragePainter {
    let bounds: CGRect
    private var width: CGFloat { bounds.width }

    private static let ink = NSColor(Palette.ink)
    private static let muted = NSColor(Palette.inkSoft)
    private static let faint = NSColor(Palette.inkFaint)
    private static let accent = NSColor(Palette.accent)
    private static let soft = NSColor(Palette.accentSoft)
    private static let hover = NSColor(Palette.chrome)
    private static let track = NSColor(Palette.track)

    func background(active: Bool, focused: Bool, hovered: Bool) {
        guard active || hovered || focused else { return }
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)
        if active || hovered {
            (active ? Self.soft : Self.hover).setFill()
            path.fill()
        }
        if focused {
            Self.accent.setStroke()
            path.lineWidth = 1.5
            path.stroke()
        }
    }

    func folder(_ row: SpaceRow, detail: String, active: Bool) {
        icon(row.symbol, center: 16, points: 13, active: active)
        let font = NSFont.systemFont(ofSize: 12.5, weight: active ? .semibold : .regular)
        let digits = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        text(row.name, at: CGPoint(x: 31, y: 5), width: width - 58, font: font, color: Self.ink)
        text(detail, at: CGPoint(x: 31, y: 22), width: width - 58, font: digits, color: Self.muted)
        if row.isFolder { icon("chevron.right", center: width - 13, points: 9, active: active) }
        bar(start: 31, share: row.share, active: active)
    }

    func file(_ row: HeavyRow, detail: String, active: Bool) {
        icon(active ? "checkmark.square.fill" : "square", center: 18, points: 15, active: active)
        icon(row.symbol, center: 45, points: 13, active: active)
        let name = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        let size = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
        text(row.name, at: CGPoint(x: 63, y: 5), width: width - 159, font: name, color: Self.ink)
        text(
            row.size,
            at: CGPoint(x: width - 89, y: 5),
            width: 82,
            font: size,
            color: Self.ink,
            right: true
        )
        text(
            detail,
            at: CGPoint(x: 63, y: 22),
            width: width - 77,
            font: .systemFont(ofSize: 11),
            color: Self.muted
        )
        bar(start: 63, share: row.share, active: active)
    }

    func note(_ note: String) {
        let rect = NSRect(x: 10, y: 8, width: max(1, width - 20), height: 40)
        (note as NSString).draw(
            with: rect,
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: [.font: NSFont.systemFont(ofSize: 11.5), .foregroundColor: Self.faint]
        )
    }

    private func text(
        _ text: String,
        at point: CGPoint,
        width: CGFloat,
        font: NSFont,
        color: NSColor,
        right: Bool = false
    ) {
        guard width >= 2 else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        style.alignment = right ? .right : .left
        let box = NSRect(origin: point, size: CGSize(width: width, height: 17))
        (text as NSString).draw(in: box, withAttributes: [
            .font: font, .foregroundColor: color, .paragraphStyle: style
        ])
    }

    private struct Icon: Hashable {
        let name: String
        let points: CGFloat
        let active: Bool
    }

    /// The possible symbols come from our fixed set of file types.
    private static var icons: [Icon: NSImage] = [:]

    private func icon(_ name: String, center: CGFloat, points: CGFloat, active: Bool) {
        let key = Icon(name: name, points: points, active: active)
        let image: NSImage
        if let existing = Self.icons[key] {
            image = existing
        } else {
            let config = NSImage.SymbolConfiguration(pointSize: points, weight: .regular)
                .applying(.init(paletteColors: [active ? Self.accent : Self.faint]))
            guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(config) else { return }
            Self.icons[key] = symbol
            image = symbol
        }
        let origin = NSPoint(
            x: (center - image.size.width / 2).rounded(),
            y: (21 - image.size.height / 2).rounded()
        )
        image.draw(
            in: CGRect(origin: origin, size: image.size),
            from: .zero,
            operation: .sourceOver,
            fraction: 1,
            respectFlipped: true,
            hints: nil
        )
    }

    private func bar(start: CGFloat, share: Double, active: Bool) {
        let length = width - start - 9
        guard length > 0 else { return }
        var area = NSRect(x: start, y: 40, width: length, height: 3)
        Self.track.setFill()
        NSBezierPath(roundedRect: area, xRadius: 1.5, yRadius: 1.5).fill()
        guard share > 0 else { return }
        area.size.width = max(min(3, length), length * min(1, share))
        Self.accent.withAlphaComponent(active ? 1 : 0.52).setFill()
        NSBezierPath(roundedRect: area, xRadius: 1.5, yRadius: 1.5).fill()
    }
}
