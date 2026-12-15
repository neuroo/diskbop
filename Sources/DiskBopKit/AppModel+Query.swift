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
}
