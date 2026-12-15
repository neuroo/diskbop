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
        /// `-1` for an item that did not come from the index — an app's
        /// leftovers, found by looking rather than by browsing.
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
        var deviceID: Int32 = 0
        var isCloudOnly = false
        var needsLocalFile = false

        var id: String { path }
    }

    private(set) var revision: UInt64 = 0
    @ObservationIgnored private var sorted: [Item]?
    private(set) var items: [String: Item] = [:] {
        didSet {
            revision &+= 1
            sorted = nil
        }
    }

    var chosen: [Item] {
        // A non-observed cache still needs to track mutations when read
        // inside a SwiftUI body.
        _ = revision
        if let sorted { return sorted }
        let result = items.values.sorted {
            $0.allocated == $1.allocated ? $0.path < $1.path : $0.allocated > $1.allocated
        }
        sorted = result
        return result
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
        guard !items.isEmpty, node > 0, Int(node) < inventory.count else { return false }
        return items[inventory.path(of: inventory.reviewableNode(for: Int(node)))] != nil
    }

    /// Adds or removes one item, keeping the set free of overlaps.
    ///
    /// Choosing a folder replaces anything already chosen inside it, and
    /// choosing something already covered by a chosen folder does nothing:
    /// either way the same bytes are counted once and moved once.
    func toggle(node: Int32, in inventory: Inventory) {
        guard node > 0, Int(node) < inventory.count,
              !inventory.flags(of: Int(node)).contains(.removed) else { return }
        let item = makeItem(node: node, in: inventory)
        if items.removeValue(forKey: item.id) != nil { return }
        if isCovered(item.path) { return }
        add([item])
    }

    /// Puts items in that did not come out of an index.
    ///
    /// Everything else here is chosen from the file list, so it has a node
    /// number and its identity is the index's. An app's leftovers are found by
    /// looking in Library rather than by browsing, so they arrive as paths —
    /// and `node` is `-1` to say exactly that, because a node number they do
    /// not have would be a node number belonging to something else.
    ///
    /// They go through the same review sheet and the same identity re-check
    /// immediately before anything moves, which is what makes them safe.
    func add(_ newItems: [Item]) {
        for item in newItems where !isCovered(item.path) && !StorageBoundary.isInTrash(item.path) {
            if item.isDirectory {
                let prefix = item.path + "/"
                items = items.filter { !$0.key.hasPrefix(prefix) }
            }
            items[item.id] = item
        }
    }

    func remove(_ item: Item) {
        items.removeValue(forKey: item.id)
    }

    /// One pass over Review even for thousands of individually moved files.
    func removeMoved(_ paths: Set<String>) {
        guard !paths.isEmpty, !items.isEmpty else { return }
        items = items.filter { path, _ in
            var candidate = path[...]
            while !candidate.isEmpty {
                if paths.contains(String(candidate)) { return false }
                guard let end = candidate.lastIndex(of: "/") else { break }
                candidate = candidate[..<end]
            }
            return true
        }
    }

    /// Unchoose a kept file and any parent that would take it along.
    func protect(_ path: String) {
        var current = path[...]
        while !current.isEmpty {
            items.removeValue(forKey: String(current))
            guard let slash = current.lastIndex(of: "/") else { return }
            current = current[..<slash]
        }
    }

    func clear() {
        items.removeAll()
    }

    /// True when a chosen folder already contains this path.
    private func isCovered(_ path: String) -> Bool {
        guard !items.isEmpty else { return false }
        var parent = path[...]
        while let split = parent.lastIndex(of: "/"), split != parent.startIndex {
            parent = parent[..<split]
            if items[String(parent)]?.isDirectory == true { return true }
        }
        return false
    }

    /// Items the current results do not show, so the review screen can say so
    /// instead of presenting a list someone cannot reconcile with the window
    /// behind it.
    func hiddenFrom(_ results: QueryResults, in inventory: Inventory) -> [Item] {
        let shown = Set(results.nodes.compactMap { node -> String? in
            guard node > 0, Int(node) < inventory.count else { return nil }
            return inventory.path(of: inventory.reviewableNode(for: Int(node)))
        })
        return chosen.filter { !shown.contains($0.path) }
    }

    /// The reviewable items for a set of nodes, with overlaps removed — the
    /// same rule the selection itself follows, so trashing straight from a row
    /// and trashing from the review list cannot disagree.
    static func items(for nodes: [Int32], in inventory: Inventory) -> [Item] {
        let selection = ReviewSelection()
        var seen = Set<Int>()
        for node in nodes where node > 0 && Int(node) < inventory.count {
            let item = inventory.reviewableNode(for: Int(node))
            guard !inventory.flags(of: Int(node)).contains(.removed), seen.insert(item).inserted else {
                continue
            }
            selection.toggle(node: Int32(item), in: inventory)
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
            isDirectory: flags.contains(.directory),
            deviceID: inventory.deviceID,
            isCloudOnly: flags.contains(.dataless)
        )
    }
}
