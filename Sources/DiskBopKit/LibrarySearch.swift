//
//  LibrarySearch.swift
//  DiskBop
//

import Foundation
import DiskBopCore

/// A snapshot of exactly the file lists included in the search. No live disk
/// or access grant crosses to the worker. Results for replaced lists expire.
struct LibrarySearch: Equatable, Sendable {
    struct Source: Equatable, Sendable {
        let identity: VolumeIdentity
        let name: String
        let inventory: Inventory
        let canReveal: Bool

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.identity == rhs.identity && lhs.name == rhs.name && lhs.canReveal == rhs.canReveal
                && lhs.inventory.revision == rhs.inventory.revision
        }
    }

    struct Hit: Identifiable, Sendable {
        let identity: VolumeIdentity
        let diskName: String
        let canReveal: Bool
        let node: Int32
        let name: String
        let path: String
        let size: Int64
        let modified: Date?
        var id: String { "\(identity.rawValue)-\(node)" }
    }

    let query: FileQuery
    let sources: [Source]

    @MainActor
    init(_ text: String, includingConnected: Bool, model: AppModel) {
        var query = FileQuery()
        query.searchText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        query.minimumVisibleBytes = model.settings.minimumVisibleBytes
        query.includeHidden = model.settings.showsHiddenFiles
        self.query = query
        guard query.searchText.count >= 2 else { sources = []; return }
        sources = model.disks.compactMap { disk in
            guard let inventory = disk.inventory, includingConnected || !disk.volume.isMounted,
                  disk.volume.isMounted || !disk.volume.isEncrypted else { return nil }
            return Source(
                identity: disk.identity,
                name: disk.volume.name,
                inventory: inventory,
                canReveal: disk.volume.isMounted && !disk.isMap && disk.includes(inventory)
            )
        }
    }

    func run() async -> [Hit] {
        var hits: [Hit] = []
        for source in sources {
            if Task.isCancelled { return [] }
            let inventory = source.inventory
            let results = await InventoryQuery.search(query, on: inventory, limit: 20)
            guard !Task.isCancelled else { return [] }
            for node in results.nodes {
                hits.append(Hit(
                    identity: source.identity,
                    diskName: source.name,
                    canReveal: source.canReveal,
                    node: node,
                    name: inventory.name(of: Int(node)),
                    path: inventory.path(of: Int(node)),
                    size: inventory.allocatedSize[Int(node)],
                    modified: inventory.modifiedDate(of: Int(node))
                ))
            }
        }
        let sorted = hits.sorted { lhs, rhs in
            lhs.size == rhs.size ? lhs.id < rhs.id : lhs.size > rhs.size
        }
        return Array(sorted.prefix(60))
    }
}

/// Compute a disconnected card's contents once per index, never just because
/// the user typed a search or moved the mouse over the card.
struct LibrarySummary: Sendable {
    struct Key: Equatable {
        let index: UInt64?
        let media: Date?
        let hidden: Bool
    }

    let key: Key
    let folders: [(name: String, size: Int64)]
    let events: [MediaEvents.Event]

    static func read(
        _ inventory: Inventory, children: ChildIndex?, table: MediaTable, key: Key
    ) async -> Self {
        let children = children ?? ChildIndex(inventory)
        let folders = largest(inventory, children: children, includeHidden: key.hidden)
        var events: [MediaEvents.Event] = []
        if !table.isEmpty, !Task.isCancelled {
            let set = MediaSet.of(inventory, children: children, table: table, includeHidden: key.hidden)
            let sorted = MediaEvents.of(set, in: inventory, table: table)
                .filter { $0.grouping == .run }.sorted { $0.allocated > $1.allocated }
            events = Array(sorted.prefix(3))
        }
        return Self(key: key, folders: folders, events: events)
    }

    static func largest(
        _ inventory: Inventory, children: ChildIndex?, includeHidden: Bool
    ) -> [(name: String, size: Int64)] {
        var query = FileQuery()
        query.includeHidden = includeHidden
        let results = InventoryQuery.browse(
            0,
            in: inventory,
            children: children ?? ChildIndex(inventory),
            query: query,
            limit: 5,
            foldersOnly: true
        )
        return results.nodes.map { (inventory.name(of: Int($0)), inventory.allocatedSize[Int($0)]) }
    }
}
