//
//  ReviewSelection.swift
//  DiskBop
//

import Observation
import DiskBopCore

/// What someone has chosen to look at again before deciding anything.
///
/// Selecting is not deleting, and nothing is ever selected for you. The
/// selection survives a change of filter — which means it can contain items the
/// current filter hides, and the review screen has to show those too, or a file
/// would be moved that the person could no longer see.
@MainActor
@Observable
final class ReviewSelection {

    /// A chosen item, with everything needed to show and re-check it later
    /// copied out of the index. Node numbers move when an index is rebuilt;
    /// a path and an identity do not.
    struct Item: Identifiable, Hashable, Sendable {
        let node: Int32
        let path: String
        let name: String
        let allocated: Int64
        let logical: Int64
        let fileID: UInt64
        /// Seconds since 2001, as the index holds it, so a file rewritten in
        /// place to the same length is still recognised as changed.
        let modified: Int32
        let isPackage: Bool
        let isDirectory: Bool

        var id: String { path }
    }

    private(set) var items: [String: Item] = [:]

    var chosen: [Item] {
        items.values.sorted { $0.allocated > $1.allocated }
    }

    var count: Int { items.count }
    var isEmpty: Bool { items.isEmpty }
    var totalAllocated: Int64 { items.values.reduce(0) { $0 + $1.allocated } }

    /// Through the same reviewable node `toggle` uses.
    ///
    /// Asking about the raw node made a row inside a package permanently
    /// unticked: clicking it added the package, and the checkbox — looking up
    /// the file's own path — never found it.
    func contains(node: Int32, in inventory: Inventory) -> Bool {
        items[inventory.path(of: inventory.reviewableNode(for: Int(node)))] != nil
    }

    /// Adds or removes one item, keeping the set free of overlaps.
    ///
    /// Choosing a folder replaces anything already chosen inside it, and
    /// choosing something already covered by a chosen folder does nothing:
    /// either way the same bytes are counted once and moved once.
    func toggle(node: Int32, in inventory: Inventory) {
        let item = makeItem(node: node, in: inventory)
        if items.removeValue(forKey: item.id) != nil { return }
        if isCovered(item.path) { return }
        let prefix = item.path + "/"
        items = items.filter { !$0.key.hasPrefix(prefix) }
        items[item.id] = item
    }

    func remove(_ item: Item) {
        items.removeValue(forKey: item.id)
    }

    func clear() {
        items.removeAll()
    }

    /// True when a chosen folder already contains this path.
    private func isCovered(_ path: String) -> Bool {
        items.keys.contains { path.hasPrefix($0 + "/") }
    }

    /// Items the current results do not show, so the review screen can say so
    /// instead of presenting a list someone cannot reconcile with the window
    /// behind it.
    func hiddenFrom(_ results: QueryResults, in inventory: Inventory) -> [Item] {
        let shown = Set(results.nodes.map { inventory.path(of: Int($0)) })
        return chosen.filter { !shown.contains($0.path) }
    }

    /// The reviewable items for a set of nodes, with overlaps removed — the
    /// same rule the selection itself follows, so trashing straight from a row
    /// and trashing from the review list cannot disagree.
    static func items(for nodes: [Int32], in inventory: Inventory) -> [Item] {
        let selection = ReviewSelection()
        for node in nodes {
            selection.toggle(node: node, in: inventory)
        }
        return selection.chosen
    }

    private func makeItem(node: Int32, in inventory: Inventory) -> Item {
        // A file inside an app or a photo library is offered as the app or the
        // library. Choosing a database from inside one is how a library gets
        // destroyed.
        let index = inventory.reviewableNode(for: Int(node))
        let flags = inventory.flags(of: index)
        return Item(
            node: Int32(index),
            path: inventory.path(of: index),
            name: inventory.name(of: index),
            allocated: inventory.allocatedSize[index],
            logical: inventory.logicalSize[index],
            fileID: inventory.fileID[index],
            modified: inventory.modified[index],
            isPackage: flags.contains(.package),
            isDirectory: flags.contains(.directory)
        )
    }
}
