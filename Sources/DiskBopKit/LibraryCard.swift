//
//  LibraryCard.swift
//  DiskBop
//

import AppKit
import SwiftUI
import DiskBopCore

/// A library is one thing to the person who owns it, and its contents are
/// that app's business. Never expanded, never counted item by item, and always
/// with the way out: the app that owns it.
struct LibraryCard: View {

    enum App: String {
        case photos = "Photos"
        case iMovie = "iMovie"
        case finalCut = "Final Cut Pro"

        init?(fileName: String) {
            let lowered = fileName.lowercased()
            if lowered.hasSuffix(".photoslibrary") || lowered.hasSuffix(".aplibrary") {
                self = .photos
            } else if lowered.hasSuffix(".imovielibrary") || lowered.hasSuffix(".theater") {
                self = .iMovie
            } else if lowered.hasSuffix(".fcpbundle") {
                self = .finalCut
            } else {
                return nil
            }
        }

        var path: String {
            switch self {
            case .photos: "/System/Applications/Photos.app"
            case .iMovie: "/Applications/iMovie.app"
            case .finalCut: "/Applications/Final Cut Pro.app"
            }
        }

        var symbol: String {
            switch self {
            case .photos: "photo.stack"
            case .iMovie: "film.stack"
            case .finalCut: "film.stack"
            }
        }

        /// The one thing about each that surprises people when their disk
        /// fills up, and that DiskBop deliberately does not touch.
        var note: String {
            switch self {
            case .photos:
                "Photos can keep full-size originals in iCloud and smaller copies on this Mac. "
                    + "That is a Photos setting, and DiskBop doesn't change it."
            case .iMovie:
                "iMovie keeps its renders and its originals inside the library. "
                    + "Manage them in iMovie; DiskBop doesn't look inside."
            case .finalCut:
                "Final Cut keeps render files, optimised media and proxies inside the library. "
                    + "Manage them in Final Cut Pro; DiskBop doesn't look inside."
            }
        }
    }

    struct Found: Identifiable {
        let name: String
        let size: Int64
        let app: App

        var id: String { name }
    }

    let library: Found

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: library.app.symbol)
                .font(.system(size: 16))
                .foregroundStyle(Palette.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(library.name) · \(ByteText.short(library.size)). "
                    + "Manage it in \(library.app.rawValue).")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.ink)
                Text(library.app.note)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkFaint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Open \(library.app.rawValue)") {
                NSWorkspace.shared.open(URL(filePath: library.app.path))
            }
            .buttonStyle(.bopQuiet)
        }
        .padding(10)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.surface)
        }
    }
}
