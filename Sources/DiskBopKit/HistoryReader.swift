//
//  HistoryReader.swift
//  DiskBopKit
//

import Foundation
import DiskBopCore

/// Read immutable values outside SwiftUI. An encrypted disk never opens a
/// history directory, even when it has no in-memory snapshots yet.
struct HistoryReader: Sendable {
    let identity: VolumeIdentity
    let memory: [DirectorySnapshot]
    let usesFiles: Bool

    @MainActor
    init(_ disk: Disk) {
        identity = disk.identity
        memory = disk.memorySnapshots
        usesFiles = memory.isEmpty && !disk.volume.isEncrypted && !disk.isMap
    }

    private var days: [Date] {
        usesFiles ? HistoryStore.snapshotDays(for: identity) : memory.map(\.takenAt).sorted(by: >)
    }

    private func snapshot(_ day: Date) -> DirectorySnapshot? {
        if usesFiles { return HistoryStore.loadSnapshot(day, for: identity) }
        return memory.first { Calendar.current.isDate($0.takenAt, inSameDayAs: day) }
    }

    struct Page: Sendable {
        var days: [Date] = []
        var pins: [HistoryStore.Pin] = []
        var comparison: InventoryDiff?
        var rows: [InventoryDiff.FolderChange] = []
        var nodes: [UInt64: Int32] = [:]
        var differentLocation = false
    }

    func compare(
        _ day: Date?, to index: Inventory, under scope: Int32, children: ChildIndex?
    ) async -> Page {
        var page = Page(days: days)
        if usesFiles { page.pins = HistoryStore.loadPins(for: identity).sorted { $0.day > $1.day } }
        guard !Task.isCancelled, let chosen = day ?? page.days.first, let before = snapshot(chosen),
              scope >= 0, Int(scope) < index.count else { return page }
        guard before.rootPath == index.rootPath else {
            page.differentLocation = true
            return page
        }
        guard !Task.isCancelled else { return page }
        let diff = InventoryDiff(from: before, to: index)
        guard !Task.isCancelled else { return page }
        page.rows = diff.inside(index.fileID[Int(scope)])
        page.comparison = diff
        let map = children.flatMap { $0.accounts(for: index) ? $0 : nil } ?? ChildIndex(index)
        for child in map.children(of: scope) {
            let at = Int(child)
            if at & 4095 == 0, Task.isCancelled { return Page() }
            guard index.isDirectory(at), !index.flags(of: at).contains(.removed) else { continue }
            page.nodes[index.fileID[at]] = child
        }
        return page
    }

    /// Keep a bounded list in reverse chronological order. Changing a search
    /// should not sort and copy a whole week of unrelated changes.
    static func disappeared(
        in log: ChangeLog, under path: String?, search: String, limit: Int = 200
    ) async -> [FileChange] {
        guard limit > 0 else { return [] }
        let prefix = path.map { $0 == "/" ? "/" : $0 + "/" }
        var found: [FileChange] = []
        for (offset, record) in log.records.reversed().enumerated() {
            if offset & 1023 == 0, Task.isCancelled { return [] }
            guard record.operation == .moved || record.operation == .removed || record.operation == .trashed
            else { continue }
            if let prefix, record.path != path && !record.path.hasPrefix(prefix) { continue }
            if !search.isEmpty, !record.name.localizedCaseInsensitiveContains(search) { continue }
            found.append(record)
            if found.count == limit { break }
        }
        return found
    }

    func attribution(root: String?, scopeName: String?, now: Date) async -> WeatherAttribution.Attribution? {
        // Only the two endpoints take part in the comparison.
        let cutoff = now.addingTimeInterval(-Weather.windowDays * 86_400)
        let ordered = days.prefix(Int(Weather.windowDays) + 2)
        func endpoint(_ day: Date) -> DirectorySnapshot? {
            guard !Task.isCancelled, let value = snapshot(day), value.takenAt >= cutoff,
                  root == nil || value.rootPath == root else { return nil }
            return value
        }
        guard let first = ordered.reversed().lazy.compactMap(endpoint).first,
              let last = ordered.lazy.compactMap(endpoint).first, first.rootPath == last.rootPath,
              first.takenAt < last.takenAt else { return nil }
        return WeatherAttribution.of([first, last], scopeName: scopeName, now: now)
    }

    /// The recap needs each day's total and two full snapshots. Strip the
    /// intervening days down to their single root record as we read them.
    func year(changes: ChangeLog, inventory: Inventory?) async -> YearInFiles.Recap? {
        var snapshots: [DirectorySnapshot] = []
        for day in days {
            guard !Task.isCancelled else { return nil }
            guard let next = snapshot(day), !next.folders.isEmpty,
                  inventory == nil || next.rootPath == inventory?.rootPath else { continue }
            if snapshots.count > 1 {
                let middle = snapshots.removeLast()
                snapshots.append(DirectorySnapshot(
                    takenAt: middle.takenAt,
                    rootPath: middle.rootPath,
                    isPartial: middle.isPartial,
                    folders: Array(middle.folders.prefix(1))
                ))
            }
            snapshots.append(next)
        }
        guard !Task.isCancelled else { return nil }
        return YearInFiles.recap(snapshots: snapshots, changes: changes, inventory: inventory)
    }

    static func gap(
        from before: DirectorySnapshot, to index: Inventory, since start: Date
    ) async -> GapReport? {
        guard !Task.isCancelled, before.rootPath == index.rootPath else { return nil }
        let diff = InventoryDiff(from: before, to: index)
        guard !diff.changes.isEmpty else { return nil }
        return GapReport(
            from: start,
            to: diff.to,
            changes: Array(diff.changes.lazy.filter { !$0.name.isEmpty }.prefix(50)),
            bytesAdded: diff.bytesAdded,
            bytesRemoved: diff.bytesRemoved,
            affected: diff.changes.count - (diff.changes.contains { $0.name.isEmpty } ? 1 : 0),
            partial: diff.isPartial
        )
    }
}
