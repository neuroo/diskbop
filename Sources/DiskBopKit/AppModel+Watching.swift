//
//  AppModel+Watching.swift
//  DiskBop
//

import Foundation
import DiskBopCore

@MainActor
extension AppModel {

    func setWatching(_ watching: Bool, for disk: Disk) {
        guard !disk.isMap, !disk.isEjecting, !disk.volume.isTemporaryImage else { return }
        let wasWatching = disk.isWatching
        disk.isWatching = watching
        if watching {
            startWatching(disk)
            if !wasWatching {
                queueReconciliation(for: disk)
                if disk.volume.isMounted { Task { await refreshCapacity(of: disk) } }
            }
        } else {
            stopFileUpdates(for: disk)
        }
        scheduleCapacityChecks()
        saveRecords()
    }

    func setFileUpdatesPaused(_ paused: Bool, for disk: Disk) {
        guard !disk.isMap, !disk.isEjecting, !disk.volume.isTemporaryImage,
              disk.arePausedFileUpdates != paused else { return }
        disk.arePausedFileUpdates = paused
        if paused {
            stopFileUpdates(for: disk)
        } else if disk.isWatching {
            startWatching(disk)
            queueReconciliation(for: disk)
        }
        saveRecords()
    }

    /// The agent can take over automatic updates during a user-requested scan.
    func stopFileUpdates(for disk: Disk, preservingManualScan: Bool = false) {
        disk.replay?.cancel()
        disk.replay = nil
        disk.watchID = UUID()
        if !preservingManualScan || disk.isPassiveScan || !disk.pendingBatch.isEmpty {
            disk.scanToken?.cancel()
            disk.scanToken = nil
            disk.isPassiveScan = false
            disk.phase = nil
            disk.pendingBatch = []
            disk.waitingForMemory = false
        }
        disk.wantsReconciliation = false
        disk.refreshPacing = IndexUpkeep.Pacing()
        disk.cancelIndexSave()
        disk.watcher?.stop()
        disk.watcher = nil
        pendingChanges[disk.identity] = nil
        refreshTasks.removeValue(forKey: disk.identity)?.cancel()
    }

    func startWatching(_ disk: Disk) {
        // The background agent already has this one. Two watchers on one tree
        // do the work twice and write over each other's answers.
        guard !disk.isEjecting, !disk.isMap, disk.isWatching, !isAgentKeeping(disk) else { return }
        guard disk.watcher == nil, !disk.arePausedFileUpdates,
              let root = disk.accessURL, disk.volume.isMounted else { return }
        let identity = disk.identity
        let owner = disk.watchID
        disk.watcher = FileWatcher(paths: [root.path(percentEncoded: false)]) { [weak self] changes in
            Task { @MainActor [weak self] in
                guard let self, self.disks.first(where: { $0.identity == identity })?.watchID == owner else {
                    return
                }
                self.absorb(changes, for: identity)
            }
        }
        if disk.watcher == nil {
            disk.failure = "File updates couldn’t start. You can still rescan this folder."
        }
    }

    /// Changed directories are collected and applied together. A burst — an
    /// archive unpacking, a build running — becomes one refresh of the folders
    /// involved rather than one per file.
    func absorb(_ changes: FileChanges, for identity: VolumeIdentity) {
        guard let disk = disks.first(where: { $0.identity == identity }),
              !disk.isEjecting, disk.isWatching, !disk.arePausedFileUpdates, disk.volume.isMounted,
              disk.accessURL != nil, !isAgentKeeping(disk) else { return }
        guard !disk.wantsReconciliation else { return }
        if changes.needsFullReconciliation {
            pendingChanges[identity] = nil
            queueReconciliation(for: disk)
            return
        }
        // Saving an index inside a watched home folder must not trigger another save.
        let own = AppSupport.ownPath
        let paths = changes.directories.lazy.filter { !IndexUpkeep.isOwnWrite($0, under: own) }
        enqueue(paths, for: disk)
        if disk.scanToken == nil, disk.wantsReconciliation || pendingChanges[identity]?.isEmpty == false {
            scheduleRefresh(for: identity)
        }
    }

    func queueReconciliation(for disk: Disk) {
        guard disk.isWatching, !disk.arePausedFileUpdates, disk.accessURL != nil,
              disk.volume.isMounted, !isAgentKeeping(disk) else { return }
        disk.wantsReconciliation = true
        if disk.scanToken == nil { scheduleRefresh(for: disk.identity) }
    }

    private func drain(_ disk: Disk) {
        resumeIndexSaveIfNeeded(for: disk)
        let pending = disk.inventory != nil && pendingChanges[disk.identity]?.isEmpty == false
        if disk.wantsReconciliation || pending { scheduleRefresh(for: disk.identity) }
    }

    func scheduleRefresh(for identity: VolumeIdentity) {
        guard !underMemoryPressure, refreshTasks[identity] == nil,
              let disk = disks.first(where: { $0.identity == identity }) else { return }
        let wait = disk.refreshPacing.delay(
            entries: disk.inventory?.count ?? 0, fullScan: disk.wantsReconciliation
        )
        refreshTasks[identity] = Task { [weak self] in
            do { try await Task.sleep(for: wait) } catch { return }
            guard !Task.isCancelled else { return }
            self?.refreshTasks[identity] = nil
            await self?.applyPendingChanges(for: identity)
        }
    }

    func applyPendingChanges(for identity: VolumeIdentity, initiatedByUser: Bool = false) async {
        guard !underMemoryPressure || initiatedByUser else { return }
        refreshTasks.removeValue(forKey: identity)?.cancel()
        guard let disk = disks.first(where: { $0.identity == identity }), disk.phase == nil,
              !disk.isEjecting, disk.scanToken == nil, !disk.isMap,
              disk.volume.isMounted, disk.accessURL != nil else { return }
        if disk.wantsReconciliation {
            guard disk.isWatching, !disk.arePausedFileUpdates, !isAgentKeeping(disk) else {
                disk.wantsReconciliation = false
                return
            }
            // A scheduled folder refresh may have turned into a full scan.
            if !initiatedByUser, disk.refreshPacing.remaining(fullScan: true) > .zero {
                scheduleRefresh(for: identity)
                return
            }
            disk.wantsReconciliation = false
            await scan(disk, passive: true)
            return
        }
        guard let inventory = disk.inventory,
              let paths = pendingChanges.removeValue(forKey: identity), !paths.isEmpty else { return }

        // Claim the batch before suspending. A second event for the very same
        // directory during I/O must end up in the next batch.
        disk.pendingBatch = paths
        let token = ScanToken()
        disk.scanToken = token
        disk.isPassiveScan = !initiatedByUser
        defer { if disk.scanToken == nil { drain(disk) } }
        let options = scanOptions(for: disk, passive: !initiatedByUser)
        let previousCheck = disk.lastCheckedAt
        let refreshed = await ScanService.refresh(
            inventory,
            children: disk.childIndex,
            dirtyPaths: Array(paths),
            options: options,
            token: token,
            previousCheck: previousCheck
        )
        if disk.scanToken === token, !token.isCancelled, !refreshed.outcome.changes.isEmpty {
            await loadChangesIfNeeded(on: disk)
        }
        guard disk.scanToken === token else { return }
        disk.scanToken = nil
        disk.isPassiveScan = false
        disk.pendingBatch = []
        guard !token.isCancelled else { return }
        guard disk.inventory?.revision == inventory.revision else {
            enqueue(paths, for: disk)
            return
        }
        if !initiatedByUser {
            disk.refreshPacing.finishedBatch(entries: refreshed.inventory.count)
        }
        await apply(refreshed, replacing: inventory, on: disk)
    }

    private func apply(_ refreshed: RefreshedIndex, replacing inventory: Inventory, on disk: Disk) async {
        let outcome = refreshed.outcome
        let here = currentFolderPath(on: disk)
        let coverageChanged = inventory.isCompletelyCovered != refreshed.inventory.isCompletelyCovered
            || inventory.unreadable != refreshed.inventory.unreadable
            || inventory.stoppedEarly != refreshed.inventory.stoppedEarly
        if outcome.isEmpty && !coverageChanged {
            disk.lastCheckedAt = Date()
            if disk.replay == nil && pendingChanges[disk.identity]?.isEmpty != false {
                disk.loadedSnapshot = nil
                disk.loadedAt = nil
            }
            return
        }
        disk.inventory = refreshed.inventory
        disk.stoppedAtEntryLimit = refreshed.inventory.stoppedEarly
        disk.childIndex = refreshed.children
        prepareTools(for: disk)
        leaveSiftIfRenumbered(disk)
        disk.twins = nil
        // The report is a list of files as they were. Something has moved,
        // so it may be offering one that is now in the Trash.
        disk.duplicatesOutOfDate = true
        disk.filesUpdatedAt = Date()
        if selectedDisk === disk {
            restoreLocation(here, in: disk)
            runQuery()
        }
        closeTheGap(for: disk)
        record(outcome.changes, for: disk)
        // Only the media files that actually changed are asked about, one
        // at a time. Nothing runs when nothing changes.
        if outcome.addedSubtree { disk.mediaUpdatedAt = Date() }
        Task { await refreshMedia(for: disk, changes: outcome.changes) }
        noteActivity(outcome.folderDeltas, for: disk)
        checkAllowances(for: disk)
        captureSnapshotIfNeeded(for: disk)
        await saveIndex(for: disk)
        await refreshCapacity(of: disk)
    }

    /// Encrypted disks keep the change log in memory only.
    func record(_ changes: [FileChange], for disk: Disk) {
        disk.lastCheckedAt = Date()
        guard settings.keepsHistory, !changes.isEmpty else { return }
        let trimmed = disk.changeLog.append(contentsOf: changes)
        guard !disk.volume.isEncrypted, !disk.volume.isTemporaryImage else { return }
        HistoryWriter.append(changes, to: disk.changeLog, trimmed: trimmed, for: disk.identity)
    }

    // MARK: - Scanning

    // Scans and refreshes share one token per disk. Only its owner can install results.
    private func claimScan(on disk: Disk, root: URL, passive: Bool) -> ScanToken {
        // A manual scan supersedes a queued retry. Leaving its sleeping task
        // registered would hold even normal changes until the old deadline.
        refreshTasks.removeValue(forKey: disk.identity)?.cancel()
        preserveInterruptedBatch(on: disk)
        disk.replay?.cancel()
        disk.replay = nil
        disk.scanToken?.cancel()
        let token = ScanToken()
        disk.scanToken = token
        disk.wantsReconciliation = false
        disk.isPassiveScan = passive
        disk.phase = passive ? .catchingUp : .reading(entries: 0, directory: root.lastPathComponent)
        return token
    }

    func scan(_ disk: Disk, passive: Bool = false) async {
        guard !disk.isEjecting, !disk.isMap, let root = disk.accessURL, disk.volume.isMounted else { return }
        if underMemoryPressure {
            disk.waitingForMemory = true
            if passive { disk.wantsReconciliation = true }
            return
        }
        disk.waitingForMemory = false
        if passive && (disk.scanToken != nil || !disk.isWatching || disk.arePausedFileUpdates) { return }
        let token = claimScan(on: disk, root: root, passive: passive)
        defer {
            if disk.scanToken === token {
                disk.scanToken = nil
                disk.phase = nil
                disk.isPassiveScan = false
                drain(disk)
            }
        }
        disk.beginScan()
        let started = ContinuousClock.now
        disk.failure = nil

        let identity = disk.identity
        startWatching(disk)
        let options = scanOptions(for: disk, passive: passive)
        let outcome = await ScanService.scan(
            root: root,
            options: options,
            token: token
        ) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.updateProgress(event, for: identity, token: token)
            }
        }
        guard disk.scanToken === token else { return }
        switch outcome {
        case .success(let result):
            guard result.isUsable else { return }
            let children = await ScanService.childIndex(of: result.inventory)
            guard disk.scanToken === token, !token.isCancelled || result.reachedEntryLimit else { return }
            install(result, children: children, on: disk, passive: passive)
            disk.refreshPacing.finishedScan(entries: result.inventory.count, started: started)
            await saveIndex(for: disk, force: !passive)
        case .failure(let failure):
            disk.failure = failure.isPermissionDenied
                ? "DiskBop couldn't open this folder. Choose it again to allow access."
                : "Couldn't read this folder: \(failure.reason)."
            if failure.isPermissionDenied {
                stopFileUpdates(for: disk)
                disk.grant?.release()
                disk.grant = nil
                disk.accessURL = nil
            }
        }
        guard disk.scanToken === token else { return }
        await refreshCapacity(of: disk)
    }

    private func updateProgress(_ event: ScanProgress, for identity: VolumeIdentity, token: ScanToken) {
        guard let disk = disks.first(where: { $0.identity == identity }),
              disk.scanToken === token, disk.phase != nil else { return }
        if !disk.isPassiveScan {
            disk.phase = .reading(entries: event.entries, directory: event.currentDirectory)
        }
        disk.noteProgress(entries: event.entries)
    }

    private func install(_ result: ScanResult, children: ChildIndex, on disk: Disk, passive: Bool) {
        disk.endScan(entries: result.inventory.count)
        let here = currentFolderPath(on: disk)
        disk.stoppedAtEntryLimit = result.reachedEntryLimit
        disk.inventory = result.inventory
        disk.childIndex = children
        prepareTools(for: disk)
        leaveSiftIfRenumbered(disk)
        closeTheGap(for: disk)
        disk.twins = nil
        disk.duplicatesOutOfDate = true
        disk.filesUpdatedAt = Date()
        disk.lastCheckedAt = disk.filesUpdatedAt
        if selectedDisk === disk {
            focusedNode = nil
            cancelPendingTrash()
            if !passive { review.clear() }
            restoreLocation(here, in: disk)
            runQuery()
        }
        disk.phase = nil
        captureSnapshotIfNeeded(for: disk)
    }
}
