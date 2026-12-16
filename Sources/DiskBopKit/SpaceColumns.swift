//
//  SpaceColumns.swift
//  DiskBop
//

import Foundation
import DiskBopCore

/// One row of the space browser, worked out once when the location changes.
///
/// Everything the row draws is in here as a value, including the text. A row
/// that formats its own size and counts its own contents does it again on
/// every redraw, and SwiftUI redraws far more often than anyone expects — the
/// same reason the review sheet's storage line and the Reel's "also on" line
/// were moved out of their view bodies.
struct SpaceRow: Identifiable, Equatable {
    let node: Int32
    let name: String
    let size: String
    let detail: String?
    let symbol: String
    /// Against the largest thing beside it, so the top row's bar is full and
    /// the rest are read against it. A share of the folder would leave every
    /// bar invisible in a folder of a thousand equal things.
    let share: Double
    let isFolder: Bool
    let badge: String?

    var id: Int32 { node }
}

/// One folder, as a column.
struct SpaceColumn: Identifiable, Equatable {
    let folder: Int32
    let path: String
    let name: String
    let total: String
    let rows: [SpaceRow]
    /// Which row the trail goes through, so a column shows the way on.
    let opened: Int32?
    /// What the column is not showing, said out loud.
    let footnote: String?

    var id: Int32 { folder }

    /// Keep a second reusable table in the layout when going back to the root.
    static let placeholder = Self(
        folder: -1, path: "", name: "", total: "", rows: [], opened: nil, footnote: nil
    )
}

enum SpaceColumns {

    /// Every folder on the trail, each as a column, root first.
    ///
    /// All of them together, rather than a column asking for its own contents
    /// when it appears: one slice of the child map per folder is tens of
    /// microseconds, and doing it in one place is what lets the columns that
    /// did not change be handed exactly the values they had before — which is
    /// how clicking into a folder leaves the rest of the screen alone.
    static func of(
        trail: [Int32],
        in inventory: Inventory,
        children: ChildIndex,
        query: FileQuery,
        rowsPerColumn: Int = 250
    ) -> [SpaceColumn] {
        guard children.accounts(for: inventory) else { return [] }
        return trail.enumerated().compactMap { position, folder in
            guard InventoryQuery.isNavigable(folder, in: inventory) else { return nil }
            // The last column is where somebody is looking, so it is the one
            // that gets the long list.
            let isLast = position == trail.count - 1
            let opened = isLast ? nil : trail[position + 1]
            let results = InventoryQuery.browse(
                folder,
                in: inventory,
                children: children,
                query: query,
                limit: isLast ? 1_000 : rowsPerColumn,
                foldersOnly: true
            )
            let folders = results.nodes
            let largest = folders.first.map { inventory.allocatedSize[Int($0)] } ?? 0
            return SpaceColumn(
                folder: folder,
                path: inventory.path(of: Int(folder)),
                name: position == 0 ? inventory.root.lastPathComponent : inventory.name(of: Int(folder)),
                total: ByteText.short(inventory.allocatedSize[Int(folder)]),
                rows: folders.map { row($0, in: inventory, largest: largest) },
                opened: opened,
                footnote: footnote(results, folders: folders.count, floor: query.visibilityFloor)
            )
        }
    }

    private static func row(_ node: Int32, in inventory: Inventory, largest: Int64) -> SpaceRow {
        let index = Int(node)
        let flags = inventory.flags(of: index)
        let isFolder = flags.contains(.directory) && !flags.contains(.package)
        let size = inventory.allocatedSize[index]
        let unknown = isFolder && inventory.descendants[index] == 0
            && (flags.contains(.unreadable) || inventory.stoppedEarly)
        return SpaceRow(
            node: node,
            name: inventory.name(of: index),
            size: unknown ? "—" : ByteText.short(size),
            detail: detail(index, flags: flags, isFolder: isFolder, in: inventory),
            symbol: symbol(flags, index: index, in: inventory),
            share: largest > 0 ? Double(size) / Double(largest) : 0,
            isFolder: isFolder,
            badge: badge(flags)
        )
    }

    private static func detail(
        _ index: Int,
        flags: Inventory.Flags,
        isFolder: Bool,
        in inventory: Inventory
    ) -> String? {
        if isFolder || flags.contains(.package) {
            let count = Int(inventory.descendants[index])
            if count > 0 { return Count.items(count) }
            if flags.contains(.unreadable) { return "Couldn’t read" }
            if inventory.stoppedEarly { return "Size unknown" }
            return flags.contains(.package) ? "Package" : "Empty"
        }
        guard let date = inventory.modifiedDate(of: index) else { return "Unknown date" }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    static func symbol(_ flags: Inventory.Flags, index: Int, in inventory: Inventory) -> String {
        if flags.contains(.package) { return "shippingbox.fill" }
        if flags.contains(.directory) { return "folder.fill" }
        return inventory.fileKind(of: index).symbolName
    }

    /// One badge, not four. A narrow column has room for the one thing that
    /// changes what a row means, and being only in iCloud is that thing: its
    /// size is real and its storage is not, so moving it frees nothing here.
    static func badge(_ flags: Inventory.Flags) -> String? {
        if flags.contains(.dataless) { return "iCloud" }
        if flags.contains(.duplicateLink) { return "Counted once" }
        if flags.contains(.unreadable) { return "Not read" }
        if flags.contains(.incompleteSubtree) { return "Partly unread" }
        return nil
    }

    /// What the column is not showing, said out loud — which now includes the
    /// files, since they are listed beside the columns rather than in them.
    private static func footnote(
        _ results: QueryResults,
        folders: Int,
        floor: Int64
    ) -> String? {
        var parts: [String] = []
        let leaves = results.separateLeaves
        if results.hasMore {
            parts.append("Showing \(folders.formatted()) of \(results.matchCount.formatted()) folders")
        }
        if leaves > 0 {
            parts.append(leaves == 1 ? "1 file here" : "\(leaves.formatted()) files here")
        }
        if results.hiddenBelowFloor > 0 {
            parts.append("\(results.hiddenBelowFloor.formatted()) item"
                + (results.hiddenBelowFloor == 1 ? "" : "s")
                + " under \(ByteText.short(floor))")
        }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " · ")
    }
}

/// One of the biggest files below where somebody is standing.
struct HeavyRow: Identifiable, Equatable {
    let node: Int32
    let reviewPath: String
    let name: String
    let size: String
    let date: String
    /// Where it is, relative to the folder in view — the part that is news.
    /// The absolute path is the same prefix on every row and would push the
    /// only interesting part off the end.
    let location: String
    let symbol: String
    let share: Double
    let badge: String?

    var id: Int32 { node }
}

extension SpaceColumns {

    /// The same rows, from a list of nodes somebody else chose.
    ///
    /// Strata uses this: a year's files are a query's answer rather than a
    /// walk down the child map, and there is no reason for them to be drawn
    /// any differently once they are found.
    static func heavyRows(
        nodes: [Int32],
        in inventory: Inventory,
        under scope: Int32
    ) -> [HeavyRow] {
        heavyRows(
            SpaceTrail.Weight(
                items: nodes.map {
                    SpaceTrail.Heavy(
                        node: $0,
                        allocated: inventory.allocatedSize[Int($0)],
                        modified: inventory.modified[Int($0)]
                    )
                },
                total: 0,
                count: nodes.count,
                isPartial: false
            ),
            in: inventory,
            under: scope
        )
    }

    static func heavyRows(
        _ weight: SpaceTrail.Weight,
        in inventory: Inventory,
        under scope: Int32
    ) -> [HeavyRow] {
        let largest = weight.items.first?.allocated ?? 0
        let prefix = scope == 0 ? inventory.root.path(percentEncoded: false)
                                : inventory.path(of: Int(scope))
        return weight.items.map { item in
            let index = Int(item.node)
            let flags = inventory.flags(of: index)
            return HeavyRow(
                node: item.node,
                reviewPath: inventory.path(of: inventory.reviewableNode(for: index)),
                name: inventory.name(of: index),
                size: ByteText.short(item.allocated),
                date: inventory.modifiedDate(of: index)
                    .map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "Unknown date",
                location: location(of: index, in: inventory, under: prefix),
                symbol: symbol(flags, index: index, in: inventory),
                share: largest > 0 ? Double(item.allocated) / Double(largest) : 0,
                badge: badge(flags)
            )
        }
    }

    private static func location(of index: Int, in inventory: Inventory, under prefix: String) -> String {
        let parent = Int(inventory.parent[index])
        guard parent > 0 else { return "In this folder" }
        let path = inventory.path(of: parent)
        guard path.hasPrefix(prefix) else { return path }
        let rest = path.dropFirst(prefix.count).drop { $0 == "/" }
        return rest.isEmpty ? "In this folder" : String(rest)
    }
}
