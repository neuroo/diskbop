//
//  FileList.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

/// The rows themselves.
///
/// Split out from the screen around them because a list that lazily builds
/// thousands of rows and a screen that presents six sheets are different jobs,
/// and because the row body is the one place in the app where an extra
/// allocation is multiplied by everything on the disk.
struct FileList: View {

    let model: AppModel
    let disk: Disk
    let inventory: Inventory
    let largest: Int64
    @Binding var allowanceFor: String?

    var body: some View {
        LazyVStack(spacing: 0) {
                ForEach(model.results.nodes, id: \.self) { node in
                    FileRow(
                        inventory: inventory,
                        node: node,
                        largest: largest,
                        isChosen: model.review.contains(node: node, in: inventory),
                        isFocused: model.focusedNode == node,
                        showsLocation: model.query.isSearching,
                        twin: model.twinPhrase(for: node),
                        allowance: model.allowanceReading(forNode: node, on: disk),
                        allowsTrash: !disk.isMap,
                        onToggle: { model.review.toggle(node: node, in: inventory) },
                        onOpen: { model.open(folder: node) },
                        onTrash: { model.requestTrash([node]) },
                        onGiveAllowance: disk.isMap
                            ? nil
                            : { allowanceFor = inventory.path(of: Int(node)) },
                        onSift: { model.sift([node], on: disk) },
                        onShowInMedia: {
                            model.open(folder: node)
                            model.tab = .media
                        }
                    )
                    .id(node)
                    Divider().overlay(Palette.cardEdge.opacity(0.6)).padding(.leading, 58)
                }
                if model.results.hiddenBelowFloor > 0 {
                    // A short list must never be mistaken for a complete one.
                    Text(hiddenNote)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.inkFaint)
                        .padding(.top, 12)
                }
                if model.results.hasMore {
                    // Never presented as the whole answer.
                    Text("Showing the first \(model.results.nodes.count) of "
                        + "\(model.results.matchCount.formatted()) items.")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.inkFaint)
                        .padding(.vertical, 16)
                }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var hiddenNote: String {
        let count = model.results.hiddenBelowFloor
        let floor = ByteText.short(model.settings.minimumVisibleBytes)
        return count == 1
            ? "1 item under \(floor) is not shown."
            : "\(count.formatted()) items under \(floor) are not shown."
    }
}
