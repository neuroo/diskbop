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
    /// The app somebody asked about, by path and name.
    @Binding var leftoversFor: LeftoverScan.App?

    var body: some View {
        let canReveal = !disk.isMap && disk.volume.isMounted && disk.accessURL != nil
        let canTrash = disk.allowsFileChanges
        let nodes = model.results.nodes
        return LazyVStack(spacing: 0) {
            // A vertical slot survives navigation. All row content and
            // actions use the immutable node for this body evaluation.
            ForEach(nodes.indices, id: \.self) { position in
                let node = nodes[position]
                FileRow(
                    inventory: inventory,
                    node: node,
                    largest: largest,
                    isChosen: model.review.contains(node: node, in: inventory),
                    isFocused: model.focusedNode == node,
                    showsLocation: model.query.isSearching,
                    twin: model.twinPhrase(for: node),
                    allowance: model.allowanceReading(forNode: node, on: disk),
                    allowsTrash: canTrash,
                    allowsReveal: canReveal,
                    onToggle: {
                        if current(node, at: position) { model.review.toggle(node: node, in: inventory) }
                    },
                    onOpen: { if current(node, at: position) { model.open(folder: node) } },
                    onTrash: {
                        if current(node, at: position) { model.requestTrash([node], alwaysConfirm: true) }
                    },
                    onGiveAllowance: disk.isMap
                        ? nil
                        : { if current(node, at: position) { allowanceFor = inventory.path(of: Int(node)) } },
                    onSift: canReveal ? {
                        if current(node, at: position) { model.sift([node], on: disk) }
                    } : nil,
                    onFindLeftovers: !canTrash ? nil : {
                        guard current(node, at: position) else { return }
                        leftoversFor = LeftoverScan.app(
                            at: inventory.path(of: Int(node)),
                            named: inventory.name(of: Int(node))
                        )
                    },
                    onShowInMedia: {
                        guard current(node, at: position) else { return }
                        model.open(folder: node)
                        model.tab = .media
                    }
                )
            }
            if model.results.hiddenBelowFloor > 0 {
                // A short list must never be mistaken for a complete one.
                Text(hiddenNote)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkFaint)
                    .padding(.top, 12)
            }
            if model.results.hasMore || model.queryPage > 0 {
                pagination
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private func current(_ node: Int32, at position: Int) -> Bool {
        model.selectedDisk === disk && disk.inventory?.revision == inventory.revision
            && model.results.nodes.indices.contains(position) && model.results.nodes[position] == node
    }

    private var pagination: some View {
        let size = model.query.isSearching ? 500 : 1_000
        let start = size * model.queryPage
        let end = start + model.results.nodes.count
        let count = model.results.matchCount.formatted()
        return HStack(spacing: 16) {
            Button("Previous") { model.previousFilePage() }
                .disabled(model.queryPage == 0)
            Text("\((start + 1).formatted())–\(end.formatted()) of \(count)")
                .monospacedDigit().foregroundStyle(Palette.inkSoft)
            Button("Next") { model.nextFilePage() }
                .disabled(!model.results.hasMore)
        }
        .buttonStyle(.bopSoft)
        .padding(.vertical, 16)
    }

    private var hiddenNote: String {
        let count = model.results.hiddenBelowFloor
        let floor = ByteText.short(model.settings.minimumVisibleBytes)
        return count == 1
            ? "1 item under \(floor) is not shown."
            : "\(count.formatted()) items under \(floor) are not shown."
    }
}
