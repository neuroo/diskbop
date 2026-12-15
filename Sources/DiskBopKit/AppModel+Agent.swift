//
//  AppModel+Agent.swift
//  DiskBop
//
//  Getting out of the agent's way, and taking the work back when it stops.
//
//  Exactly one process keeps a disk current at a time. While the agent has a
//  disk the app starts no watcher and runs no refresh on it: it reloads the
//  index from the file when the agent rewrites it, which is a mapped read and
//  a memcpy per column. When the agent stops — switched off, or nothing left
//  to watch — everything is as it was before there was one.
//

import Foundation
import DiskBopCore

@MainActor
extension AppModel {

    // MARK: - Wiring

    /// Only while background indexing is switched on. With it off there is no
    /// agent to find, and watching for one would be a wake-up an hour for a
    /// question with a known answer.
    func startAgentBridge() {
        guard settings.keepsIndexingWhileClosed else { return }
        agent.start { [weak self] in self?.agentChanged() }
        agentChanged()
    }

    func stopAgentBridge() {
        agent.stop()
    }

    /// Whether the agent — not the app — is keeping this disk current.
    func isAgentKeeping(_ disk: Disk) -> Bool {
        settings.keepsIndexingWhileClosed && disk.isWatching && !disk.arePausedFileUpdates
            && !disk.volume.isEncrypted && !disk.isMap && disk.volume.isMounted
            && agent.isKeeping(disk.identity)
    }

    /// Something changed in the index folder: the agent came or went, or it
    /// rewrote an index the app is holding.
    func agentChanged() {
        agent.reload()
        for disk in disks where disk.isWatching {
            if isAgentKeeping(disk) {
                handOver(disk)
            } else if disk.watcher == nil {
                startWatching(disk)
                catchUpWhileAway(disk)
            }
        }
        Task { await reloadIndexesFromAgent() }
    }

    /// Lets the agent have a disk.
    ///
    /// The watcher and the queued changes go; a scan somebody asked for and is
    /// watching happen does not. Cancelling that because a background process
    /// turned up would take a progress bar off the screen mid-count.
    private func handOver(_ disk: Disk) {
        if disk.isPassiveScan || !disk.pendingBatch.isEmpty {
            stopFileUpdates(for: disk)
            return
        }
        disk.replay?.cancel()
        disk.replay = nil
        disk.watchID = UUID()
        disk.wantsReconciliation = false
        disk.refreshPacing = IndexUpkeep.Pacing()
        disk.cancelIndexSave()
        disk.watcher?.stop()
        disk.watcher = nil
        pendingChanges[disk.identity] = nil
        refreshTasks[disk.identity]?.cancel()
        refreshTasks[disk.identity] = nil
    }

    // MARK: - Taking its answer

    /// Reads back any index the agent has written since the app last looked.
    ///
    /// This is the whole point of deferring: the work happened once, in the
    /// other process, and the app pays a mapped read for it rather than
    /// walking the tree again.
    func reloadIndexesFromAgent() async {
        for disk in disks where isAgentKeeping(disk) {
            guard agent.hasNewerIndex(for: disk.identity), disk.scanToken == nil else { continue }
            let scope = disk.scopeID
            let revision = disk.inventory?.revision
            let stamp = agent.entry(for: disk.identity)?.indexWrittenAt
            // The index this disk was loaded from at launch is often already
            // the agent's latest, and reading it again is a second copy of the
            // same columns for nothing.
            if let written = agent.entry(for: disk.identity)?.indexWrittenAt,
               let have = disk.loadedAt, have >= written {
                agent.noteIndexLoaded(disk.identity)
                continue
            }
            guard let url = AppSupport.indexFile(for: disk.identity.rawValue),
                  let inventory = await ScanService.loadIndex(from: url), disk.includes(inventory) else {
                continue
            }
            let children = await ScanService.childIndex(of: inventory)
            guard disk.scopeID == scope, disk.scanToken == nil, isAgentKeeping(disk),
                  disk.inventory?.revision == revision,
                  agent.entry(for: disk.identity)?.indexWrittenAt == stamp
            else { continue }
            agent.noteIndexLoaded(disk.identity)
            let here = currentFolderPath(on: disk)
            disk.inventory = inventory
            disk.childIndex = children
            prepareTools(for: disk)
            disk.lastSavedRevision = inventory.revision
            disk.stoppedAtEntryLimit = inventory.stoppedEarly
            disk.duplicatesOutOfDate = true
            leaveSiftIfRenumbered(disk)
            disk.twins = nil
            disk.filesUpdatedAt = agent.entry(for: disk.identity)?.indexWrittenAt ?? Date()
            if let capacity = agent.entry(for: disk.identity)?.capacity { disk.capacity = capacity }
            guard selectedDisk === disk else { continue }
            restoreLocation(here, in: disk)
            runQuery()
        }
    }

    // MARK: - The switch

    /// Turning it on registers the agent with launchd; turning it off takes it
    /// away again and the app picks the work back up.
    func setBackgroundIndexing(_ wanted: Bool) throws {
        try AgentService.setEnabled(wanted)
        settings.keepsIndexingWhileClosed = wanted
        if wanted {
            startAgentBridge()
        } else {
            stopAgentBridge()
            agent.reload()
            for disk in disks where disk.isWatching && disk.watcher == nil {
                startWatching(disk)
                catchUpWhileAway(disk)
            }
        }
    }

    // MARK: - Saying so

    /// What the disk card's files line should read.
    ///
    /// A disk the agent is keeping current is not stale just because this
    /// process has not touched it, and saying "files updated 4 hours ago" when
    /// something has been keeping them current all morning would be a lie by
    /// omission.
    func filesFreshness(for disk: Disk) -> String? {
        guard isAgentKeeping(disk), !disk.state.isBusy else { return disk.filesFreshness }
        guard let updated = agent.entry(for: disk.identity)?.indexWrittenAt
            ?? disk.filesUpdatedAt else {
            return "Kept up to date in the background"
        }
        return "Files updated \(Freshness(since: updated).phrase) · "
            + "kept up to date in the background"
    }
}
