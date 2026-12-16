//
//  AppModel+Memory.swift
//  DiskBopKit
//

import DiskBopCore

@MainActor
extension AppModel {
    func enqueue(_ paths: some Sequence<String>, for disk: Disk) {
        if !IndexUpkeep.enqueue(paths, into: &pendingChanges[disk.identity, default: []]) {
            disk.wantsReconciliation = true
        }
        if pendingChanges[disk.identity]?.isEmpty == true { pendingChanges[disk.identity] = nil }
    }

    func preserveInterruptedBatch(on disk: Disk) {
        guard !disk.pendingBatch.isEmpty else { return }
        enqueue(disk.pendingBatch, for: disk)
        disk.pendingBatch = []
    }

    func memoryPressureChanged(_ level: MemoryMonitor.Level) {
        underMemoryPressure = level != .normal
        agentReload.setPaused(underMemoryPressure)
        for disk in disks {
            let identity = disk.identity
            if !underMemoryPressure {
                disk.waitingForMemory = false
                resumeIndexSaveIfNeeded(for: disk)
                if disk.wantsReconciliation || pendingChanges[identity]?.isEmpty == false {
                    scheduleRefresh(for: identity)
                }
                continue
            }
            disk.invalidateTools()
            disk.twins = nil
            disk.gapTask?.cancel()
            disk.gapTask = nil
            disk.loadedSnapshot = nil
            disk.loadedAt = nil
            if !disk.volume.isEncrypted, disk.hasLoadedChanges, !disk.changeLog.isEmpty,
               !(selectedDisk === disk && tab == .changes) {
                disk.changeLog = ChangeLog()
                disk.hasLoadedChanges = false
            }
            refreshTasks.removeValue(forKey: identity)?.cancel()
            if disk.isWatching, !disk.arePausedFileUpdates, disk.volume.isMounted, disk.accessURL != nil {
                disk.waitingForMemory = true
            }
            if level == .critical {
                stopFindingDuplicates(on: disk)
                cancelMedia(for: disk)
            }
            guard let token = disk.scanToken, level == .critical || disk.isPassiveScan else { continue }
            let passive = disk.isPassiveScan
            let full = disk.phase != nil
            preserveInterruptedBatch(on: disk)
            token.cancel()
            disk.scanToken = nil
            disk.phase = nil
            disk.isPassiveScan = false
            if passive, full { disk.wantsReconciliation = true }
            if !passive, full {
                disk.failure = "Scan stopped to save memory. Try a smaller folder or a lower scan limit."
            }
        }
    }
}
