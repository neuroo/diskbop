//
//  SpaceColumnView.swift
//  DiskBop
//

import SwiftUI

/// One folder, as a column of what is inside it, heaviest first.
///
/// Takes values and nothing else — no model, no inventory — so what it draws
/// is settled before it is asked to draw it.
struct SpaceColumnView: View {

    let column: SpaceColumn
    let revision: UInt64
    /// The column somebody is standing in, rather than one they came through.
    let isLast: Bool
    let width: CGFloat
    /// Already resolved to nothing for a column that is not the last one: the
    /// cursor lives in the folder somebody is standing in.
    let focused: Int32?
    let onOpen: (Int32) -> Void
    var actions: ((Int32) -> ItemActions?)?
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            SpaceList(
                content: .folders(column, focused: focused),
                location: column.path,
                revision: revision,
                perform: onOpen,
                actions: actions
            )
        }
        .frame(width: width)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(column.id == 0 && isLast ? "Folders" : column.name)
                .font(.display(13, .semibold))
                .foregroundStyle(isLast ? Palette.ink : Palette.inkSoft)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            Text(column.total)
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(Palette.inkFaint)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Divider().overlay(Palette.cardEdge) }
    }
}
