//
//  DriveArtwork.swift
//  DiskBop
//

import AppKit
import SwiftUI

/// The picture on a disk card.
///
/// A deliberately quiet register. The first version of this tried to redraw
/// the avatar's chassis — platter, spindle, read arm — as vector art, and it
/// lost: the mascot is a rendered illustration with real material depth, and a
/// hand-drawn copy of it sitting two inches away read as a cheap imitation of
/// the thing it was imitating. So these do not compete. They are flat, crisp
/// and iconic, and they belong to the avatar through its *colours* — the
/// iridescent wash behind each glyph is the character's own rim, sampled.
///
/// Everything here is a static shape or gradient. No blurs and no per-frame
/// work: these sit on screen for as long as the window is open.
struct DriveArtwork: View {

    enum Shape {
        case internalDrive
        case external
        case locked

        init(_ volume: DiscoveredVolume) {
            if volume.isEncrypted, !volume.isMounted {
                self = .locked
            } else {
                self = volume.connection == .internalDisk ? .internalDrive : .external
            }
        }

        var symbol: String {
            switch self {
            case .internalDrive: "internaldrive.fill"
            case .external: "externaldrive.fill"
            case .locked: "lock.fill"
            }
        }
    }

    var shape: Shape
    var isDimmed = false
    var width: CGFloat = 116

    var body: some View {
        RoundedRectangle(cornerRadius: width * 0.26, style: .continuous)
            .fill(wash)
            .overlay {
                // A light catching the top edge, which is what keeps a tile
                // from reading as a flat swatch.
                RoundedRectangle(cornerRadius: width * 0.26, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.9), .white.opacity(0.1)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: width * 0.008
                    )
            }
            .overlay { glyph }
            .frame(width: width, height: width)
            // Dimmed, never hidden: a disconnected disk's card still says what
            // it knew when it was last here.
            .saturation(isDimmed ? 0.08 : 1)
            .opacity(isDimmed ? 0.55 : 1)
            .shadow(color: Palette.midnightShadow, radius: width * 0.07, y: width * 0.035)
    }

    /// The rim's iridescence, in the order it runs around the character: cyan
    /// at the left, white across the top, pink at the upper right, then down
    /// through violet into the blue along the bottom.
    private var wash: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: Color(nsColor: Palette.ice), location: 0.00),
                .init(color: Color(nsColor: Palette.lift(Palette.periwinkle, 0.6)), location: 0.28),
                .init(color: Color(nsColor: Palette.lift(Palette.blush, 0.18)), location: 0.55),
                .init(color: Color(nsColor: Palette.lift(Palette.violet, 0.55)), location: 0.78),
                .init(color: Color(nsColor: Palette.lift(Palette.sky, 0.18)), location: 1.00),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private var glyph: some View {
        Image(systemName: shape.symbol)
            .font(.system(size: width * 0.4, weight: .medium))
            .foregroundStyle(
                LinearGradient(
                    colors: [
                        Color(nsColor: Palette.violet),
                        Color(nsColor: Palette.deepen(Palette.violet, 0.32)),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            // A hairline of light under the glyph, the way an engraved mark
            // catches the edge of the surface it is cut into.
            .shadow(color: .white.opacity(0.75), radius: 0, y: width * 0.012)
    }
}

/// The mascot: the avatar itself, never a redrawing of it.
///
/// Loaded from the library's own bundle rather than the app's asset catalog,
/// so it is there whenever this code is — including when the screens are
/// rendered for review, where a missing picture would hide a layout problem
/// behind a placeholder.
struct Mascot: View {
    var size: CGFloat = 56
    var face: Face = .resting

    /// One picture per face, loaded once. A face whose artwork has not been
    /// drawn yet falls back to the one that always exists.
    private static var images: [String: NSImage] = [:]

    private static func image(_ face: Face) -> NSImage? {
        if let cached = images[face.rawValue] { return cached }
        let url = Bundle.module.url(forResource: face.rawValue, withExtension: "png")
            ?? Bundle.module.url(forResource: Face.resting.rawValue, withExtension: "png")
        guard let url, let image = NSImage(contentsOf: url) else { return nil }
        images[face.rawValue] = image
        return image
    }

    var body: some View {
        Group {
            if let image = Self.image(face) {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                Image(systemName: "internaldrive.fill")
                    .resizable()
                    .foregroundStyle(Palette.accent)
            }
        }
        .scaledToFit()
        .frame(width: size, height: size)
    }
}
