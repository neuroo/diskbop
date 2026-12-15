//
//  AppModel+Trash.swift
//  DiskBopKit
//

import Foundation
import DiskBopCore

@MainActor
extension AppModel {
    func reflectMoves(_ outcome: TrashOutcome, items: [ReviewSelection.Item], on disk: Disk) async {
        let moved = Set(outcome.moved)
        let scope = disk.scopeID
        if !moved.isEmpty { await loadChangesIfNeeded(on: disk) }
        guard disk.scopeID == scope else { return }
        let now = Date()
        // Told apart from a file that merely vanished, because "DiskBop moved
        // this to the Trash for you" is a different answer to "where did it
        // go" than "it disappeared".
        record(items.filter { moved.contains($0.path) }.map { item in
            FileChange(
                noticedAt: now,
                previousCheck: disk.lastCheckedAt ?? now,
                operation: .trashed,
                fileID: item.fileID,
                parentFileID: 0,
                name: item.name,
                path: item.path,
                allocatedSize: item.allocated,
                modified: item.modified
            )
        }, for: disk)
        if selectedDisk === disk { review.removeMoved(moved) }
        let pairs = items.filter { moved.contains($0.path) }.map { ($0.path, $0.fileID) }
        let ids = Dictionary(pairs, uniquingKeysWith: { first, _ in first })
        await absorb(outcome, for: disk, matching: ids)
    }

    /// Brings a disk back into line after items were moved to the Trash.
    ///
    /// The folders they came out of are marked changed and re-read, which is
    /// the same path a change from anywhere else takes — so the list updates
    /// at once instead of waiting for a watcher that may not be running, and
    /// the totals above them come down by exactly what left.
    func absorb(_ outcome: TrashOutcome, for disk: Disk, matching ids: [String: UInt64] = [:]) async {
        let scope = disk.scopeID
        guard !outcome.moved.isEmpty, disk.inventory != nil else {
            await refreshCapacity(of: disk)
            return
        }
        disk.duplicatesOutOfDate = true
        disk.twins = nil

        // Compute changes off the UI thread. A watch update or a scan may
        // finish meanwhile. Commit only against the exact snapshot we read.
        var installed: UInt64?
        for _ in 0..<2 {
            guard disk.scopeID == scope, let inventory = disk.inventory else { return }
            let update = await Self.forgetting(
                outcome.moved, ids: ids, in: inventory, children: disk.childIndex
            )
            guard disk.scopeID == scope else { return }
            if inventory.revision != disk.inventory?.revision { continue }
            if let (updated, children) = update {
                let folder = currentFolderPath(on: disk)
                disk.inventory = updated
                disk.childIndex = children
                prepareTools(for: disk)
                disk.filesUpdatedAt = Date()
                disk.mediaUpdatedAt = disk.filesUpdatedAt
                disk.twins = nil
                disk.duplicatesOutOfDate = true
                installed = updated.revision
                if selectedDisk === disk {
                    restoreLocation(folder, in: disk)
                    runQuery()
                }
            }
            break
        }

        // Re-read the parent folders to update dates and catch any files
        // created at these paths while the move was in progress.
        let folders = outcome.moved.compactMap { path -> String? in
            guard let slash = path.lastIndex(of: "/") else { return nil }
            return slash == path.startIndex ? "/" : String(path[..<slash])
        }
        pendingChanges[disk.identity, default: []].formUnion(folders)
        await applyPendingChanges(for: disk.identity, initiatedByUser: true)
        guard disk.scopeID == scope else { return }
        if let installed, installed == disk.inventory?.revision, disk.scanToken == nil {
            await saveIndex(for: disk)
        }
        if disk.scopeID == scope { await refreshCapacity(of: disk) }
    }

    nonisolated private static func forgetting(
        _ paths: [String], ids: [String: UInt64], in index: Inventory, children: ChildIndex?
    ) async -> (Inventory, ChildIndex)? {
        var result = index
        var map = children
        let gone = InventoryRefresh.forget(paths: paths, in: &result, children: &map, matching: ids)
        guard gone > 0 else { return nil }
        return (result, map ?? ChildIndex(result))
    }
}
