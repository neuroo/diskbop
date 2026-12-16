//
//  SpaceHeavyFiles.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

/// The biggest files anywhere below where somebody is standing.
///
/// The reason this is here and not a filter somebody has to find: the thing
/// worth deleting is almost never directly inside the folder you are in. It is
/// four levels down in a build folder or a cache, and every disk tool that
/// only lists one folder at a time makes finding it the user's job. Listing it
/// costs one walk down the child map, which is cheaper than the search that
/// answers the same question over the whole index.
///
/// The sentence at the top is the one worth reading before any of the rows:
/// whether a handful of files *is* the problem, or whether the folder is
/// thousands of small things and picking through it will not help. That is a
/// fact about the disk, and it is the opposite of telling somebody what to
/// delete.
struct HeavyFiles: View {

    let model: AppModel
    let disk: Disk
    let revision: UInt64
    let rows: [HeavyRow]
    let location: String
    let isCurrent: () -> Bool
    let title: String
    /// What is true about the whole set these came out of. The one line worth
    /// reading before any of the rows, so it is the caller's to write.
    let summary: String
    /// Shown when there is nothing to list.
    var emptyNote = "There are no files here."

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(Palette.cardEdge)
            if rows.isEmpty {
                Text(emptyNote)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.inkFaint)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(24)
            } else {
                list
            }
        }
        .background(Palette.surface)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(title).lineLimit(1).truncationMode(.middle)
                    .font(.display(14, .semibold))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if !rows.isEmpty {
                    Button(allChosen ? "Deselect all" : "Select all") { toggleAll() }
                        .buttonStyle(.bopQuiet)
                }
            }
            Text(summary)
                .font(.system(size: 12))
                .foregroundStyle(Palette.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    private var inventory: Inventory? {
        guard isCurrent(), !disk.isEjecting else { return nil }
        return disk.inventory(at: revision)
    }

    private var list: some View {
        let chosen = Set(rows.lazy.filter { model.review.items[$0.reviewPath] != nil }.map(\.node))
        let canReveal = disk.volume.isMounted && disk.accessURL != nil && !disk.isMap
        return SpaceList(
            content: .files(rows, chosen: chosen),
            location: location,
            revision: revision,
            perform: { node in
                guard let inventory else { return }
                model.review.toggle(node: node, in: inventory)
            },
            reveal: canReveal ? { node in
                guard let inventory, disk.volume.isMounted, disk.includes(inventory),
                      !disk.isMap, node > 0, Int(node) < inventory.count else { return }
                TrashService.reveal(inventory.path(of: Int(node)))
            } : nil,
            actions: { node in inventory.map { ItemActions(model, disk, $0, node) } }
        )
    }

    private var allChosen: Bool {
        !rows.isEmpty && rows.allSatisfy { model.review.items[$0.reviewPath] != nil }
    }

    /// Ticking is not choosing: the review sheet is still the only thing that
    /// moves anything, and it re-checks every item's identity before it does.
    private func toggleAll() {
        guard let inventory else { return }
        let choosing = !allChosen
        for row in rows where model.review.contains(node: row.node, in: inventory) != choosing {
            model.review.toggle(node: row.node, in: inventory)
        }
    }
}
