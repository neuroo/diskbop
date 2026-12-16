//
//  AppModel+Query.swift
//  DiskBop
//

import Foundation
import DiskBopCore

/// Immutable inputs for one page. No file I/O and no reference to a live disk.
struct FilePage: Sendable {
    let inventory: Inventory
    let children: ChildIndex?
    let query: FileQuery
    let disk: VolumeIdentity
    var twins: Twins.Index?
    let after: Int32?
    let now: Date

    /// A small folder should respond in the same event as the click. Expensive
    /// cases yield so the next keystroke or disk switch can cancel them.
    var runsInBackground: Bool {
        if query.isSearching {
            if query.elsewhere != .any { return true }
            let scope = Int(query.scope)
            let size = scope > 0 && scope < inventory.count && children != nil
                ? Int(inventory.descendants[scope]) : inventory.count
            if !query.searchText.utf8.allSatisfy({ $0 < 128 }) { return size >= 2_000 }
            return size >= 125_000
        }
        guard let children else { return inventory.count >= 100_000 }
        return children.children(of: query.scope).count >= 100_000
    }

    struct Output: Sendable {
        let results: QueryResults
        let map: ChildIndex?
    }

    func read() -> Output {
        if query.isSearching {
            let results = InventoryQuery.run(
                query, on: inventory, now: now, twins: twins, disk: disk, children: children, after: after
            )
            return Output(results: results, map: children)
        }
        let map = children ?? ChildIndex(inventory)
        let results = InventoryQuery.browse(
            query.scope, in: inventory, children: map, query: query, after: after
        )
        return Output(results: results, map: map)
    }

    func readInBackground() async -> Output {
        guard query.isSearching else { return read() }
        let results = await InventoryQuery.search(
            query, on: inventory, now: now, twins: twins, disk: disk, children: children, after: after
        )
        return Output(results: results, map: children)
    }
}

extension AppModel {
    func cancelFileQuery() {
        queryTask?.cancel()
        queryTask = nil
        isQuerying = false
    }

    func nextFilePage() {
        guard !isQuerying, results.hasMore, let last = results.nodes.last else { return }
        pageCursors.append(last)
        runQuery()
    }

    func previousFilePage() {
        guard !isQuerying, !pageCursors.isEmpty else { return }
        pageCursors.removeLast()
        runQuery()
    }

    func runQuery() {
        cancelFileQuery()
        queryIssue = nil
        guard let disk = selectedDisk, let inventory = disk.inventory else {
            results = .none
            trail = [0]
            pageCursors.removeAll()
            queryPage = 0
            pageRevision = nil
            focusedNode = nil
            return
        }
        query.minimumVisibleBytes = settings.minimumVisibleBytes
        query.includeHidden = settings.showsHiddenFiles
        if pageRevision != inventory.revision || query != pageQuery {
            pageCursors.removeAll()
            pageRevision = inventory.revision
            pageQuery = query
            queryDate = Date()
        }
        queryPage = pageCursors.count
        trail = InventoryQuery.trail(to: query.scope, in: inventory)
        let page = FilePage(
            inventory: inventory,
            children: disk.childIndex.flatMap { $0.accounts(for: inventory) ? $0 : nil },
            query: query,
            disk: disk.identity,
            twins: nil,
            after: pageCursors.last,
            now: queryDate
        )
        guard page.runsInBackground else {
            display(page.read(), on: disk)
            return
        }
        readInBackground(page, on: disk)
    }

    private func readInBackground(_ page: FilePage, on disk: Disk) {
        // Never show the old results under new criteria, or accept a key
        // command for a node that belonged to the previous inventory.
        results = .none
        focusedNode = nil
        isQuerying = true
        queryTask = Task(priority: .userInitiated) { [weak self, weak disk] in
            guard let self, !Task.isCancelled else { return }
            var request = page
            if page.query.elsewhere != .any {
                request.twins = await self.prepareTwins(
                    for: page.query.elsewhere, on: page.disk, against: page.query.comparisonDisk
                )
                guard !Task.isCancelled else { return }
                guard request.twins != nil else {
                    self.queryTask = nil
                    self.isQuerying = false
                    self.queryIssue = self.underMemoryPressure
                        ? "Comparison paused while your Mac is low on memory. Try again later."
                        : "The other disk’s file list changed or is unavailable. Try comparing again."
                    return
                }
            }
            let output = await request.readInBackground()
            guard !Task.isCancelled else { return }
            self.queryTask = nil
            self.isQuerying = false
            guard let disk, self.selectedDisk === disk, self.query == page.query,
                  disk.inventory?.revision == page.inventory.revision else { return }
            self.display(output, on: disk)
        }
    }

    private func display(_ output: FilePage.Output, on disk: Disk) {
        if let map = output.map, let inventory = disk.inventory,
           disk.childIndex?.accounts(for: inventory) != true {
            disk.childIndex = map
        }
        results = output.results
        if let focusedNode, !results.nodes.contains(focusedNode) { self.focusedNode = nil }
    }

    // MARK: - Navigation

    func moveFocus(by offset: Int) {
        let nodes = results.nodes
        guard !nodes.isEmpty else { return }
        guard let current = focusedNode, let index = nodes.firstIndex(of: current) else {
            focusedNode = offset > 0 ? nodes.first : nodes.last
            return
        }
        focusedNode = nodes[min(max(index + offset, 0), nodes.count - 1)]
    }

    func openFocused() {
        guard let node = focusedNode else { return }
        open(folder: node)
    }

    func toggleFocusedInReview() {
        guard tab != .tools, let node = focusedNode, results.nodes.contains(node),
              let inventory = selectedDisk?.inventory else { return }
        review.toggle(node: node, in: inventory)
    }

    func trashFocused() {
        guard tab != .tools, let node = focusedNode, results.nodes.contains(node) else { return }
        requestTrash([node])
    }

    func goUp() {
        guard trail.count > 1 else { return }
        query.scope = trail[trail.count - 2]
        runQuery()
    }

    var canGoUp: Bool { trail.count > 1 }

    /// Opens the folder something used to be in. The file itself is gone; the
    /// place it was is the useful thing left to offer.
    func reveal(parentOf record: FileChange) {
        guard let disk = selectedDisk, let inventory = disk.inventory else { return }
        let index = childIndex(for: disk)
        let parentPath = URL(filePath: record.path)
            .deletingLastPathComponent()
            .path(percentEncoded: false)
        guard let node = index.node(for: parentPath, in: inventory) else { return }
        tab = .files
        open(folder: node)
    }

    var searchPrompt: String {
        guard let inventory = selectedDisk?.inventory, query.scope > 0 else {
            return "Search this disk"
        }
        return "Search \(inventory.name(of: Int(query.scope)))"
    }

    /// Compaction and rescans can renumber nodes. Return to the deepest surviving folder.
    func restoreLocation(_ path: String?, in disk: Disk) {
        guard query.scope != 0, let path, let inventory = disk.inventory else {
            query.scope = 0
            return
        }
        let index = childIndex(for: disk)
        var remaining = path[...]
        while !remaining.isEmpty {
            if let node = index.node(for: String(remaining), in: inventory),
               InventoryQuery.isNavigable(node, in: inventory) {
                query.scope = node
                return
            }
            guard let slash = remaining.lastIndex(of: "/") else { break }
            remaining = remaining[..<slash]
        }
        query.scope = 0
    }

    func currentFolderPath(on disk: Disk) -> String? {
        guard selectedDisk === disk, let index = disk.inventory, query.scope > 0,
              Int(query.scope) < index.count else { return nil }
        return index.path(of: Int(query.scope))
    }
}
