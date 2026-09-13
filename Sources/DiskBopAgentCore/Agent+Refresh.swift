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
        disk.watcher = FileWatcher(
            paths: [disk.root.path(percentEncoded: false)]
        ) { [weak self] changes in
            Task { @MainActor [weak self] in self?.absorb(changes, for: identity) }
        }
    }

    func absorb(_ changes: FileChanges, for identity: VolumeIdentity) {
        guard let disk = disks[identity] else { return }
        if changes.needsFullReconciliation {
            // The events no longer describe what happened, so patching would
            // be a guess. The whole authorised scope is read again.
            disk.pending.removeAll()
            disk.refreshTask?.cancel()
            disk.refreshTask = nil
            Task { await self.reconcile(identity) }
            return
        }
        // Against the folder this agent was handed, not against a global: it
        // is the whole point of the guard that "ours" means exactly the place
        // this process writes.
        let theirs = IndexUpkeep.worthRefreshing(changes.directories, own: paths.ownPath)
        guard !theirs.isEmpty else { return }
        disk.pending.formUnion(theirs)
        scheduleRefresh(for: identity)
    }

    private func scheduleRefresh(for identity: VolumeIdentity) {
        guard let disk = disks[identity], disk.refreshTask == nil else { return }
        let wait = IndexUpkeep.debounce(forEntries: disk.inventory.count)
        disk.refreshTask = Task { [weak self] in
            try? await Task.sleep(for: wait)
            await self?.applyPendingChanges(for: identity)
        }
    }

    func applyPendingChanges(for identity: VolumeIdentity) async {
        guard let disk = disks[identity] else { return }
        disk.refreshTask = nil
        let paths = disk.pending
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
        // Somebody claimed this disk while the refresh ran — a reconciliation,
        // or the disk being let go. Their answer is the newer one, and these
        // paths stay queued for whoever is holding it now.
        guard disk.token === token, !token.isCancelled else { return }
        disk.token = nil

        // Only what was actually applied leaves the queue; anything that
        // arrived while this ran is still waiting.
        disk.pending.subtract(paths)
        disk.inventory = refreshed.inventory
        // Kept rather than dropped: the next burst of changes then walks down
        // a map that is already current instead of rebuilding one, which is
        // the agent's largest fixed cost per refresh and the one that grew
        // with the disk rather than with what changed.
        disk.childIndex = refreshed.children
        disk.lastCheckedAt = Date()
        guard !refreshed.outcome.isEmpty else { return }
        await save(disk)
    }

    /// A full read of the authorised scope, for when the events stopped
    /// describing what happened.
    private func reconcile(_ identity: VolumeIdentity) async {
        guard let disk = disks[identity], disk.isMounted else { return }
        let token = ScanToken()
        disk.token?.cancel()
        disk.token = token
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
        // Every node number moved with the rescan.
        disk.childIndex = nil
        disk.lastCheckedAt = Date()
        await save(disk, force: true)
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
        if !force, let last = disk.indexSavedAt,
           Date().timeIntervalSince(last) < IndexUpkeep.indexSaveInterval {
            return
        }
        guard await AgentWork.saveIndex(disk.inventory, to: disk.indexFile) else { return }
        disk.indexSavedAt = Date()
        disk.indexWrittenAt = modificationDate(of: disk.indexFile) ?? Date()
        noteIndexWrite()
        // Free space is read here rather than on a clock: the disk has just
        // been written to, so it is awake and the answer is worth having.
        disk.readCapacity()
        writeStatus()
    }
}
