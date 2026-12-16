//
//  AppModel+Agent.swift
//  DiskBop
//

import Foundation
import DiskBopCore

@MainActor
extension AppModel {
    func startAgentBridge() {
        guard settings.keepsIndexingWhileClosed else { return }
        agent.start { [weak self] in self?.agentChanged() }
        agentChanged()
    }

    func stopAgentBridge() {
        agent.stop()
        agentReload.stop()
    }

    private func agentEntry(for disk: Disk) -> AgentStatus.DiskEntry? {
        guard settings.keepsIndexingWhileClosed, disk.isWatching, !disk.arePausedFileUpdates,
              !disk.volume.isEncrypted, !disk.isMap, disk.volume.isMounted else { return nil }
        return agent.entry(for: disk.identity)
    }

    func isAgentKeeping(_ disk: Disk) -> Bool {
        agentEntry(for: disk) != nil
    }

    func agentChanged() {
        agent.reload()
        for disk in disks where disk.isWatching {
            if let entry = agentEntry(for: disk) {
                stopFileUpdates(for: disk, preservingManualScan: true)
                if let written = entry.indexWrittenAt, disk.scanToken == nil,
                   disk.inventory == nil || written > (disk.agentIndexDate ?? .distantPast) {
                    agentReload.request()
                }
            } else if disk.watcher == nil {
                startWatching(disk)
                catchUpWhileAway(disk)
            }
        }
    }

    func reloadAgentIndexes() async {
        for disk in disks {
            guard !Task.isCancelled else { return }
            await reloadAgentIndex(for: disk)
        }
    }

    private func reloadAgentIndex(for disk: Disk) async {
        guard !disk.isEjecting, disk.scanToken == nil, disk.accessURL != nil,
              let written = agentEntry(for: disk)?.indexWrittenAt else { return }
        if disk.inventory != nil {
            if let loaded = disk.agentIndexDate, loaded >= written { return }
            // Startup may have restored this exact file before the agent was discovered.
            if let loaded = disk.loadedAt, loaded >= written {
                disk.agentIndexDate = written
                return
            }
        }
        let scope = disk.scopeID
        let revision = disk.inventory?.revision
        func stillCurrent() -> Bool {
            !Task.isCancelled && !underMemoryPressure && !disk.isEjecting && disk.scanToken == nil
                && disk.scopeID == scope && disk.inventory?.revision == revision
                && disks.contains(where: { $0 === disk }) && agentEntry(for: disk)?.indexWrittenAt == written
        }

        guard let inventory = await agent.loadIndex(for: disk.identity),
              stillCurrent(), disk.includes(inventory) else { return }
        let children = await ScanService.childIndex(of: inventory)
        guard stillCurrent() else { return }

        let here = currentFolderPath(on: disk)
        disk.agentIndexDate = written
        disk.inventory = inventory
        disk.childIndex = children
        prepareTools(for: disk)
        disk.lastSavedRevision = inventory.revision
        disk.stoppedAtEntryLimit = inventory.stoppedEarly
        disk.duplicatesOutOfDate = true
        leaveSiftIfRenumbered(disk)
        closeTheGap(for: disk)
        disk.filesUpdatedAt = written
        if let capacity = agent.status?.entry(for: disk.identity)?.capacity { disk.capacity = capacity }
        guard selectedDisk === disk else { return }
        focusedNode = nil
        cancelPendingTrash()
        restoreLocation(here, in: disk)
        runQuery()
    }

    func setBackgroundIndexing(_ wanted: Bool) throws {
        try AgentService.setEnabled(wanted)
        settings.keepsIndexingWhileClosed = wanted
        if wanted {
            startAgentBridge()
        } else {
            stopAgentBridge()
            for disk in disks where disk.isWatching && disk.watcher == nil {
                startWatching(disk)
                catchUpWhileAway(disk)
            }
        }
    }

    func filesFreshness(for disk: Disk) -> String? {
        guard !disk.state.isBusy, let entry = agentEntry(for: disk) else { return disk.filesFreshness }
        guard let updated = entry.indexWrittenAt ?? disk.filesUpdatedAt else {
            return "Kept up to date in the background"
        }
        return "Files updated \(Freshness(since: updated).phrase) · "
            + "kept up to date in the background"
    }
}
