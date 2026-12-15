//
//  DriveArtwork.swift
//  DiskBop
//

import AppKit
import SwiftUI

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
        Image(systemName: shape.symbol)
            .font(.system(size: width * 0.72, weight: .regular))
            .foregroundStyle(isDimmed ? Palette.inkFaint : Palette.inkSoft)
            .frame(width: width, height: width)
            .accessibilityHidden(true)
    }
}

/// The mascot: the avatar itself, never a redrawing of it.
///
/// Loaded from the library's own bundle rather than the app's asset catalog,
/// so it is there whenever this code is — including when the screens are
/// rendered for review, where a missing picture would hide a layout problem
/// behind a placeholder.
extension Mascot {

    /// The three moods the app can be in.
    ///
    /// Defined now so the artwork can be dropped in later: each face is a
    /// separate picture in the library's bundle, and until those exist the
    /// mascot has one face and nothing breaks. A face changes on an event —
    /// a scan starting, a forecast turning — and never animates between
    /// states, because a mascot that keeps moving is a mascot you end up
    /// hiding.
    enum Face: String, Sendable {
        /// Nothing is being read and nothing has grown lately.
        case resting = "Mascot"
        /// A scan is running.
        case alert = "Mascot-alert"
        /// A disk is filling fast.
        case concerned = "Mascot-concerned"
    }
}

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
