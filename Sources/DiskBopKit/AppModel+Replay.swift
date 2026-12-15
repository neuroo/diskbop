//
//  AppModel+Replay.swift
//  DiskBopKit
//

import Foundation
import DiskBopCore

@MainActor
extension AppModel {
    /// Works out what changed while DiskBop was not running, once, from the
    /// index as it was loaded against the index as it is after the first
    /// reconciliation.
    ///
    /// Cleared as soon as it is computed: the window it describes has passed,
    /// and a second refresh is DiskBop watching, not DiskBop away.
    func closeTheGap(for disk: Disk) {
        guard let before = disk.loadedSnapshot, let inventory = disk.inventory else { return }
        let start = disk.loadedAt ?? before.takenAt
        let scope = disk.scopeID
        disk.loadedSnapshot = nil
        disk.loadedAt = nil
        disk.gapTask?.cancel()
        disk.gapTask = Task(priority: .utility) { [weak disk] in
            let report = await HistoryReader.gap(from: before, to: inventory, since: start)
            guard !Task.isCancelled, let disk, disk.scopeID == scope else { return }
            disk.gap = report
            disk.gapTask = nil
        }
    }

    /// The live watcher is running before disk state is restored. Events
    /// that arrived while the app was closed can join the same debounced
    /// set, without re-reading every directory at each launch.
    func catchUpWhileAway(_ disk: Disk) {
        guard disk.watcher != nil, disk.replay == nil, !disk.wantsReconciliation,
              disk.phase == nil, !isAgentKeeping(disk) else { return }
        guard disk.volume.isRoot, let inventory = disk.inventory, disk.includes(inventory),
              inventory.isCompletelyCovered, inventory.count <= settings.maximumEntries else {
            queueReconciliation(for: disk)
            return
        }
        let owner = disk.watchID
        disk.replay = Task { [weak self, weak disk] in
            let paths = await FileWatcher.missedDirectories(in: inventory)
            guard !Task.isCancelled, let self, let disk, disk.watchID == owner else { return }
            disk.replay = nil
            guard let paths else {
                queueReconciliation(for: disk)
                return
            }
            let directories = IndexUpkeep.worthRefreshing(paths)
            if !directories.isEmpty {
                let changes = FileChanges(directories: directories, needsFullReconciliation: false)
                absorb(changes, for: disk.identity)
            } else if disk.scanToken == nil, !disk.wantsReconciliation,
                      pendingChanges[disk.identity]?.isEmpty != false {
                disk.loadedSnapshot = nil
                disk.loadedAt = nil
                disk.lastCheckedAt = Date()
            }
        }
    }
}
