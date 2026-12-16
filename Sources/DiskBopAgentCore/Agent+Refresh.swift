//
//  Agent+Refresh.swift
//  DiskBopAgentCore
//
//  Watching, and what a notification is allowed to mean.
//
//  The rules are the app's, deliberately to the letter: an FSEvents event is
//  an invalidation signal and never a byte delta, changed directories are
//  collected and applied together, and DiskBop's own writes are dropped before
//  they can become work. That last one is not a tuning matter — the index for
//  a large disk lives inside the folder being watched, so saving it arrives
//  back as a change and triggers a save. See `IndexUpkeep.isOwnWrite`.
//

import DiskBopCore
import Foundation

@MainActor
extension Agent {

    func watch(_ disk: WatchedDisk) {
        guard disk.watcher == nil else { return }
        let identity = disk.identity
        let owner = disk.watchID
        disk.watcher = FileWatcher(
            paths: [disk.root.path(percentEncoded: false)]
        ) { [weak self] changes in
            Task { @MainActor [weak self] in
                guard let self, self.disks[identity]?.watchID == owner else { return }
                self.absorb(changes, for: identity)
            }
        }
    }

    func absorb(_ changes: FileChanges, for identity: VolumeIdentity) {
        guard let disk = disks[identity], !disk.wantsReconciliation else { return }
        if changes.needsFullReconciliation {
            disk.pending = []
            disk.wantsReconciliation = true
            scheduleRefresh(for: identity)
            return
        }
        // Against the folder this agent was handed, not against a global: it
        // is the whole point of the guard that "ours" means exactly the place
        // this process writes.
        let own = paths.ownPath
        disk.enqueue(changes.directories.lazy.filter { !IndexUpkeep.isOwnWrite($0, under: own) })
        if disk.wantsReconciliation || !disk.pending.isEmpty { scheduleRefresh(for: identity) }
    }

    /// The app can hand us a snapshot from before the helper was running.
    /// The live watcher is in place before replay, so events during catch-up
    /// stay queued even if the new scan takes a long time.
    func catchUpWhileAway(_ disk: WatchedDisk) {
        disk.replay?.cancel()
        let inventory = disk.inventory
        disk.replay = Task { [weak self, weak disk] in
            let paths = await FileWatcher.missedDirectories(in: inventory)
            guard !Task.isCancelled, let self, let disk, disks[disk.identity] === disk else { return }
            disk.replay = nil
            if let paths {
                disk.enqueue(IndexUpkeep.worthRefreshing(paths, own: self.paths.ownPath))
            } else {
                disk.wantsReconciliation = true
            }
            if disk.wantsReconciliation || !disk.pending.isEmpty {
                scheduleRefresh(for: disk.identity)
            }
        }
    }

    func memoryPressureChanged(_ level: MemoryMonitor.Level) {
        underMemoryPressure = level != .normal
        indexReload.setPaused(underMemoryPressure)
        for disk in disks.values {
            if underMemoryPressure {
                disk.refreshTask?.cancel()
                disk.refreshTask = nil
                disk.childIndex = nil
                if let token = disk.token {
                    disk.wantsReconciliation = true
                    token.cancel()
                    disk.token = nil
                }
            } else {
                resumeSaveIfNeeded(disk)
                if disk.wantsReconciliation || !disk.pending.isEmpty {
                    scheduleRefresh(for: disk.identity)
                }
            }
        }
    }

    private func scheduleRefresh(for identity: VolumeIdentity) {
        guard !underMemoryPressure else { return }
        guard let disk = disks[identity], disk.refreshTask == nil, disk.token == nil,
              disk.replay == nil || disk.wantsReconciliation else { return }
        let wait = disk.refreshPacing.delay(entries: disk.inventory.count, fullScan: disk.wantsReconciliation)
        disk.refreshTask = Task { [weak self] in
            do { try await Task.sleep(for: wait) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.applyPendingChanges(for: identity)
        }
    }

    func applyPendingChanges(for identity: VolumeIdentity) async {
        guard let disk = disks[identity] else { return }
        disk.refreshTask = nil
        guard !underMemoryPressure, disk.token == nil else { return }
        defer {
            resumeSaveIfNeeded(disk)
            if disks[identity] === disk && (disk.wantsReconciliation || !disk.pending.isEmpty) {
                scheduleRefresh(for: identity)
            }
        }
        if disk.wantsReconciliation {
            guard disk.refreshPacing.remaining(fullScan: true) == .zero else { return }
            disk.wantsReconciliation = false
            disk.pending.removeAll()
            await reconcile(identity)
            return
        }
        let paths = disk.pending
        disk.pending = []
        guard !paths.isEmpty else { return }

        noteRefresh()
        let token = ScanToken()
        disk.token?.cancel()
        disk.token = token
        let refreshed = await AgentWork.refresh(
            disk.inventory,
            children: disk.childIndex,
            dirtyPaths: Array(paths),
            options: disk.scanOptions,
            token: token,
            previousCheck: disk.lastCheckedAt
        )
        guard disk.token === token, !token.isCancelled else {
            if disks[identity] === disk { disk.enqueue(paths) }
            return
        }
        disk.token = nil
        let coverageChanged = disk.inventory.unreadable != refreshed.inventory.unreadable
            || disk.inventory.stoppedEarly != refreshed.inventory.stoppedEarly
        disk.inventory = refreshed.inventory
        // Kept rather than dropped: the next burst of changes then walks down
        // a map that is already current instead of rebuilding one, which is
        // the agent's largest fixed cost per refresh and the one that grew
        // with the disk rather than with what changed.
        disk.childIndex = refreshed.children
        disk.refreshPacing.finishedBatch(entries: refreshed.inventory.count)
        disk.lastCheckedAt = Date()
        guard !refreshed.outcome.isEmpty || coverageChanged else { return }
        await save(disk)
    }

    /// A full read of the authorised scope, for when the events stopped
    /// describing what happened.
    private func reconcile(_ identity: VolumeIdentity) async {
        guard let disk = disks[identity], disk.isMounted else { return }
        disk.replay?.cancel()
        disk.replay = nil
        let token = ScanToken()
        disk.token?.cancel()
        disk.token = token
        let started = ContinuousClock.now
        let outcome = await AgentWork.scan(
            root: disk.root, options: disk.scanOptions, token: token
        )
        guard disk.token === token else { return }
        disk.token = nil
        // `maximumEntries` cancels the token to stop the walk, so testing the
        // token alone threw away a perfectly good index of a large disk — and
        // then let go of the disk, so nothing picked it up again.
        guard case .success(let result) = outcome, result.isUsable else {
            // The app asks again the next time it is opened.
            letGo(identity)
            return
        }
        disk.inventory = result.inventory
        disk.refreshPacing.finishedScan(entries: result.inventory.count, started: started)
        // Every node number moved with the rescan.
        disk.childIndex = nil
        disk.lastCheckedAt = Date()
        await save(disk)
    }

    /// Writes the index out, at most once a minute.
    ///
    /// Its only job is to make the app's next launch fast, so rewriting
    /// hundreds of megabytes on every burst of changes buys nothing and costs
    /// real disk writes. The status file goes out alongside it, which is what
    /// keeps the two describing the same moment.
    private func save(_ disk: WatchedDisk, force: Bool = false) async {
        // Throttled on when *this process* last wrote, which is not the same
        // question as how old the file is. Starting an agent a moment after
        // the app saved an index would otherwise leave it unable to write for
        // a minute, with changes it had already read sitting in memory.
        if !force, let last = disk.indexSavedAt {
            let delay = IndexUpkeep.indexSaveInterval - Date().timeIntervalSince(last)
            if delay > 0 {
                scheduleSave(disk, after: delay)
                return
            }
        }
        disk.saveTask?.cancel()
        disk.saveTask = nil
        disk.saveDeferred = false
        let revision = disk.inventory.revision
        guard let pending = await AgentWork.prepareIndex(disk.inventory, to: disk.indexFile),
              disks[disk.identity] === disk, revision == disk.inventory.revision,
              disk.indexWrittenAt == AppSupport.modificationDate(of: disk.indexFile),
              (try? pending.commit()) != nil else { return }
        disk.indexSavedAt = Date()
        disk.indexWrittenAt = AppSupport.modificationDate(of: disk.indexFile) ?? Date()
        noteIndexWrite()
        // Free space is read here rather than on a clock: the disk has just
        // been written to, so it is awake and the answer is worth having.
        disk.readCapacity()
        writeStatus()
    }

    private func resumeSaveIfNeeded(_ disk: WatchedDisk) {
        guard disk.saveDeferred, !underMemoryPressure, disk.token == nil,
              disks[disk.identity] === disk else { return }
        disk.saveDeferred = false
        scheduleSave(disk, after: 0)
    }

    /// The last burst in a busy minute still reaches the app if nothing
    /// further happens. One delayed write, no repeating timer.
    private func scheduleSave(_ disk: WatchedDisk, after delay: TimeInterval) {
        guard disk.saveTask == nil, !disk.saveDeferred else { return }
        disk.saveTask = Task { [weak self, weak disk] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, let disk, !Task.isCancelled, self.disks[disk.identity] === disk else { return }
            disk.saveTask = nil
            guard !self.underMemoryPressure, disk.token == nil else {
                disk.saveDeferred = true
                return
            }
            await self.save(disk, force: true)
        }
    }
}
