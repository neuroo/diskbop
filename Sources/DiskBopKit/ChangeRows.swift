//
//  ChangeRows.swift
//  DiskBop
//
//  The two kinds of row the Changes tab shows: a folder that changed size, and
//  something that is no longer there.
//

import SwiftUI
import DiskBopCore

/// One folder, then and now.
///
/// The checkbox is the same one the file list has, and it is the same review
/// list: nothing moves from this screen either, which is the point of having
/// exactly one route.
struct ChangeRow: View {
    let change: InventoryDiff.FolderChange
    var node: Int32?
    var isChosen = false
    var since: Date?
    var onToggle: () -> Void = {}
    var onOpen: () -> Void = {}

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 12) {
            Toggle("Add to the review list", isOn: Binding(
                get: { isChosen },
                set: { _ in onToggle() }
            ))
            .toggleStyle(.tickBox)
            .disabled(node == nil)
                .help("Add to the review list. Nothing is moved until you say so.")

            Image(systemName: symbol)
                .font(.system(size: 13))
                .foregroundStyle(tint)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 2) {
                Text(change.name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(node != nil && isHovering ? Palette.accent : Palette.ink)
                Text(sizes)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkFaint)
            }
            Spacer(minLength: 12)
            Text(deltaText)
                .font(.system(size: 13, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(tint)

            // Only where there is somewhere to go, so the row's shape says
            // whether it is a way in.
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isHovering ? Palette.accent : Palette.inkFaint)
                .opacity(node == nil ? 0 : 1)
                .frame(width: 10)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onTapGesture { if node != nil { onOpen() } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .accessibilityAddTraits(node == nil ? [] : .isButton)
    }

    /// "Downloads, 24 gigabytes, up 20 gigabytes since yesterday."
    private var spoken: String {
        var parts = [change.name]
        if let after = change.after { parts.append(ByteText.short(after)) }
        switch change.kind {
        case .grew: parts.append("up \(ByteText.short(abs(change.delta ?? 0)))")
        case .shrank: parts.append("down \(ByteText.short(abs(change.delta ?? 0)))")
        case .appeared: parts.append("new")
        case .disappeared: parts.append("gone, was \(ByteText.short(change.before ?? 0))")
        case .unknown: parts.append("part of it could not be read")
        }
        if let since {
            parts.append("since \(since.formatted(date: .abbreviated, time: .omitted))")
        }
        return parts.joined(separator: ", ")
    }

    private var symbol: String {
        switch change.kind {
        case .grew: "arrow.up.right"
        case .shrank: "arrow.down.right"
        case .appeared: "plus.circle"
        case .disappeared: "minus.circle"
        case .unknown: "questionmark.circle"
        }
    }

    /// Never red, and never carried by colour alone: every row has a glyph and
    /// a signed number beside it.
    private var tint: Color {
        switch change.kind {
        case .grew, .appeared: Palette.accent
        case .shrank, .disappeared: Palette.inkSoft
        case .unknown: Palette.warning
        }
    }

    private var sizes: String {
        switch change.kind {
        case .appeared: "new · \(ByteText.short(change.after ?? 0))"
        case .disappeared: "gone · was \(ByteText.short(change.before ?? 0))"
        case .unknown: "part of it could not be read"
        default:
            "\(ByteText.short(change.before ?? 0)) → \(ByteText.short(change.after ?? 0))"
        }
    }

    private var deltaText: String {
        guard let delta = change.delta else { return "—" }
        return (delta > 0 ? "+" : "−") + ByteText.short(abs(delta))
    }
}

/// One thing that is no longer there.
///
/// No checkbox and one action: a file that is gone cannot be chosen for
/// review, and the only useful thing to offer is where it used to be.
struct GoneRow: View {
    let record: FileChange
    var onReveal: () -> Void

    private static func symbol(for operation: FileChange.Operation) -> String {
        switch operation {
        case .trashed: "trash"
        case .moved: "arrow.turn.down.right"
        default: "minus.circle"
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: Self.symbol(for: record.operation))
                .font(.system(size: 13))
                .foregroundStyle(Palette.inkSoft)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 2) {
                Text(record.name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.ink)
                Text(record.path)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkFaint)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 12)

            VStack(alignment: .trailing, spacing: 2) {
                Text(ByteText.short(record.allocatedSize))
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(Palette.inkSoft)
                Text(phrase)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkFaint)
            }
            Button("Show where it was", action: onReveal)
                .buttonStyle(.bopQuiet)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        // The window it happened in, never a point in time DiskBop cannot
        // actually claim.
        .help("\(record.rangePhrase), noticed \(record.noticedPhrase)")
    }

    private var phrase: String {
        switch record.operation {
        case .trashed:
            "moved to the Trash by you"
        case .moved:
            record.movedTo.map { "moved to \(Self.shortened($0))" } ?? "moved"
        default:
            "gone since \(record.noticedPhrase)"
        }
    }

    /// The last two components, which is enough to recognise where something
    /// went without the row becoming a path.
    private static func shortened(_ path: String) -> String {
        let parts = path.split(separator: "/")
        return parts.suffix(3).dropLast().joined(separator: "/")
    }
}
