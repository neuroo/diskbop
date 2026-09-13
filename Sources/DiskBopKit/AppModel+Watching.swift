//
//  AppModel+Watching.swift
//  DiskBop
//
//  Keeping a disk's index current — the watcher, the debounce, and the two
//  kinds of work that can be running on a disk — and moving about in it.
//
//  Both kinds follow the same rule, and it is the whole point of this file: a
//  disk has one token, you claim it by cancelling whatever was there and
//  putting yours in, and you may only write your result back if the token is
//  still yours. Half-following that rule left a scan unable to finish and the
//  disk stuck reading "Updating files…" until the app was relaunched.
//

import Foundation
import DiskBopCore

@MainActor
extension AppModel {

    // MARK: - Watching

    func setWatching(_ watching: Bool, for disk: Disk) {
        disk.isWatching = watching
        if watching {
            startWatching(disk)
            if disk.inventory == nil, disk.accessURL != nil { Task { await scan(disk) } }
        } else {
            stopFileUpdates(for: disk)
        }
        scheduleCapacityChecks()
        saveRecords()
    }

    func setFileUpdatesPaused(_ paused: Bool, for disk: Disk) {
        disk.arePausedFileUpdates = paused
        if paused {
            stopFileUpdates(for: disk)
        } else {
            startWatching(disk)
        }
    }

    /// Stops what is running and what is about to run. Cancelling the scan
    /// without dropping the debounce left a refresh to fire a moment after the
    /// user switched updates off, and rewrite the index they had just paused.
    func stopFileUpdates(for disk: Disk) {
        disk.scanToken?.cancel()
        disk.watcher?.stop()
        disk.watcher = nil
        pendingChanges[disk.identity] = nil
        refreshTasks[disk.identity]?.cancel()
        refreshTasks[disk.identity] = nil
    }

    func startWatching(_ disk: Disk) {
        // The background agent already has this one. Two watchers on one tree
        // do the work twice and write over each other's answers.
        guard !isAgentKeeping(disk) else { return }
        guard disk.watcher == nil, !disk.arePausedFileUpdates,
              let root = disk.accessURL, disk.volume.isMounted else { return }
        let identity = disk.identity
        disk.watcher = FileWatcher(paths: [root.path(percentEncoded: false)]) { [weak self] changes in
            Task { @MainActor [weak self] in self?.absorb(changes, for: identity) }
        }
    }

    /// Changed directories are collected and applied together. A burst — an
    /// archive unpacking, a build running — becomes one refresh of the folders
    /// involved rather than one per file.
    func absorb(_ changes: FileChanges, for identity: VolumeIdentity) {
        guard let disk = disks.first(where: { $0.identity == identity }), disk.inventory != nil else {
            return
        }
        if changes.needsFullReconciliation {
            // The events no longer describe what happened, so patching would
            // be a guess. The whole authorised scope is read again.
            pendingChanges[identity] = nil
            refreshTasks[identity]?.cancel()
            refreshTasks[identity] = nil
            Task { await scan(disk) }
            return
        }
        // DiskBop's own writes are not news.
        //
        // The index for a large disk is hundreds of megabytes, it lives in the
        // app's container, and the container is inside the home folder someone
        // is most likely to have authorised. Saving it therefore lands inside
        // the watched scope, comes back as a change, and triggers a refresh —
        // which saves the index again. Left in, this rewrites a 273 MB file
        // every few seconds, forever, and it is the one failure the watching
        // design has to rule out by construction rather than by tuning.
        let ours = changes.directories.filter { !isOurs($0) }
        guard !ours.isEmpty else { return }
        pendingChanges[identity, default: []].formUnion(ours)
        scheduleRefresh(for: identity)
    }

    /// Whether a changed path is something DiskBop itself wrote.
    func isOurs(_ path: String) -> Bool {
        IndexUpkeep.isOwnWrite(path, under: AppSupport.ownPath)
    }

    /// How long changes are collected before they are acted on. The same
    /// figure the background agent waits, because they do the same work.
    private func debounce(for disk: Disk) -> Duration {
        IndexUpkeep.debounce(forEntries: disk.inventory?.count ?? 0)
    }

    func scheduleRefresh(for identity: VolumeIdentity) {
        guard refreshTasks[identity] == nil else { return }
        let wait = disks.first { $0.identity == identity }.map(debounce) ?? .milliseconds(400)
        refreshTasks[identity] = Task { [weak self] in
            try? await Task.sleep(for: wait)
            await self?.applyPendingChanges(for: identity)
        }
    }

    func applyPendingChanges(for identity: VolumeIdentity) async {
        refreshTasks[identity] = nil
        guard let disk = disks.first(where: { $0.identity == identity }),
              let inventory = disk.inventory,
              let paths = pendingChanges[identity], !paths.isEmpty else { return }

        // A full scan is in flight and is about to replace the whole index.
        // Racing it would throw one of the two answers away — and taking the
        // disk's token from under it used to leave the scan unable to finish,
        // so the card said "Updating files…" until the app was relaunched.
        //
        // The changes simply wait, queued, and the scan drains them when it
        // finishes. They are deliberately *not* rescheduled here: asking again
        // in 400 ms, over and over, for as long as a scan of a large disk
        // takes, is a poll loop — the one thing an app that sits in the menu
        // bar all day must not do.
        guard disk.phase == nil else { return }

        let token = ScanToken()
        disk.scanToken?.cancel()
        disk.scanToken = token
        // Nobody asked for this one, so it runs under everything that anyone
        // did ask for.
        let options = scanOptions(for: disk, passive: true)
        let previousCheck = disk.lastCheckedAt
        let refreshed = await ScanService.refresh(
            inventory,
            children: disk.childIndex,
            dirtyPaths: Array(paths),
            options: options,
            token: token,
            previousCheck: previousCheck
        )
        let outcome = refreshed.outcome

        // Someone claimed the disk while this ran. Their answer is the newer
        // one, and these paths stay queued for whoever is holding it now.
        guard disk.scanToken === token else { return }
        disk.scanToken = nil
        guard !token.isCancelled else { return }

        // Only what was actually applied leaves the queue; anything that
        // arrived while this ran is still waiting.
        pendingChanges[identity]?.subtract(paths)
        if pendingChanges[identity]?.isEmpty == true { pendingChanges[identity] = nil }

        let here = disk.inventory.map { $0.path(of: Int(query.scope)) }
        // The index and the map that walks down it are set together, always:
        // a map is a set of node numbers, and one left behind from the index's
        // previous state is how a folder comes to list somebody else's
        // children.
        //
        // Kept rather than dropped, because it is the map the refresh already
        // walked down with, patched as it appended. Dropping it charged every
        // refresh for a walk of the whole disk — twenty-five milliseconds a
        // time on three million entries — to answer a question the refresh had
        // just answered for itself. It comes back nil only when the refresh
        // renumbered the index, and then nothing short of a rebuild is true.
        disk.inventory = refreshed.inventory
        disk.childIndex = refreshed.children
        leaveSiftIfRenumbered(disk)
        if !outcome.isEmpty {
            disk.twins = nil
            disk.filesUpdatedAt = Date()
            if selectedDisk === disk {
                restoreLocation(here, in: disk)
                runQuery()
            }
            closeTheGap(for: disk)
            record(outcome.changes, for: disk)
            // Only the media files that actually changed are asked about, one
            // at a time. Nothing runs when nothing changes.
            let changedPaths = outcome.changes.map(\.path)
            Task { await refreshMedia(for: disk, changed: changedPaths) }
            noteActivity(outcome.folderDeltas, for: disk)
            checkAllowances(for: disk)
            captureSnapshotIfNeeded(for: disk)
            await saveIndex(for: disk)
        }
        await refreshCapacity(of: disk)
    }

    // MARK: - Keyboard

    /// Moves the keyboard cursor. Landing on the first row from nothing is
    /// what makes the arrow keys work the moment the list appears, without
    /// anyone having to click a row first.
    func moveFocus(by offset: Int) {
        let nodes = results.nodes
        guard !nodes.isEmpty else { return }
        guard let current = focusedNode, let index = nodes.firstIndex(of: current) else {
            focusedNode = offset > 0 ? nodes.first : nodes.last
            return
        }
        focusedNode = nodes[min(max(index + offset, 0), nodes.count - 1)]
    }

    /// Return, or the right arrow: go into what the cursor is on.
    func openFocused() {
        guard let node = focusedNode else { return }
        open(folder: node)
    }

    func toggleFocusedInReview() {
        guard let node = focusedNode, let inventory = selectedDisk?.inventory else { return }
        review.toggle(node: node, in: inventory)
    }

    func trashFocused() {
        guard let node = focusedNode else { return }
        requestTrash([node])
    }

    func goUp() {
        guard trail.count > 1 else { return }
        query.scope = trail[trail.count - 2]
        runQuery()
    }

    var canGoUp: Bool { trail.count > 1 }

    /// Every disk DiskBop can currently compare against.
    ///
    /// Built lazily, the first time anything asks about twins, and dropped
    /// when an index changes. A disconnected disk takes part through its saved
    /// index; an encrypted one only while it is unlocked.
    var twinIndex: Twins.Index {
        Twins.Index(tables: disks.compactMap(\.twins))
    }

    /// What to say about a row that turns up elsewhere, or `nil`. Costs
    /// nothing until the tables exist, so an ordinary list never pays for it.
    func twinPhrase(for node: Int32) -> String? {
        guard let disk = selectedDisk, disk.twins != nil, let inventory = disk.inventory else {
            return nil
        }
        let sightings = twinIndex.sightings(of: Int(node), in: inventory, on: disk.identity)
        // Where the other copy is, when it is on this disk: the last two
        // components, which is what someone recognises.
        let here = sightings.first { $0.disk == disk.identity }
        let folder = here.map { sighting -> String in
            let parent = Int(inventory.parent[Int(sighting.node)])
            guard parent > 0 else { return disk.volume.name }
            return inventory.path(of: parent)
                .split(separator: "/").suffix(2).joined(separator: "/")
        }
        return Twins.phrase(for: sightings, on: disk.identity, folder: folder)
    }

    /// Builds the tables the Elsewhere filter needs, off the main thread.
    func prepareTwins() async {
        for disk in disks where disk.twins == nil {
            guard let inventory = disk.inventory else { continue }
            disk.twins = await ScanService.twinTable(
                of: inventory,
                disk: disk.identity,
                diskName: disk.volume.name,
                lastSeen: disk.volume.isMounted ? nil : disk.lastSeen
            )
        }
    }

    /// Opens the folder something used to be in. The file itself is gone; the
    /// place it was is the useful thing left to offer.
    func reveal(parentOf record: FileChange) {
        guard let disk = selectedDisk, let inventory = disk.inventory else { return }
        let index = disk.childIndex ?? ChildIndex(inventory)
        disk.childIndex = index
        let parentPath = URL(filePath: record.path)
            .deletingLastPathComponent()
            .path(percentEncoded: false)
        guard let node = index.node(for: parentPath, in: inventory) else { return }
        tab = .files
        open(folder: node)
    }

    /// Searching runs over everything below wherever you are, so the field
    /// says where that is rather than always claiming the whole disk.
    var searchPrompt: String {
        guard let inventory = selectedDisk?.inventory, query.scope > 0 else {
            return "Search this disk"
        }
        return "Search \(inventory.name(of: Int(query.scope)))"
    }

    /// Files what a refresh watched happen into the disk's week of testimony.
    ///
    /// Never for an encrypted disk: a change log is a list of file names, and
    /// leaving one behind after the disk locks would defeat the point of
    /// locking it.
    func record(_ changes: [FileChange], for disk: Disk) {
        disk.lastCheckedAt = Date()
        guard settings.keepsHistory, !changes.isEmpty else { return }
        let trimmed = disk.changeLog.append(contentsOf: changes)
        guard !disk.volume.isEncrypted else { return }
        let log = disk.changeLog
        let identity = disk.identity
        // Through the writer, so two refreshes close together cannot have an
        // append land inside a rewrite.
        Task.detached(priority: .background) {
            await HistoryWriter.shared.append(
                changes, to: log, trimmed: trimmed, for: identity
            )
        }
    }

    /// Works out what changed while DiskBop was not running, once, from the
    /// index as it was loaded against the index as it is after the first
    /// reconciliation.
    ///
    /// Cleared as soon as it is computed: the window it describes has passed,
    /// and a second refresh is DiskBop watching, not DiskBop away.
    func closeTheGap(for disk: Disk) {
        guard let before = disk.loadedSnapshot, let inventory = disk.inventory else { return }
        disk.loadedSnapshot = nil
        let diff = InventoryDiff(from: before, to: inventory)
        guard !diff.changes.isEmpty else {
            disk.loadedAt = nil
            return
        }
        disk.gap = GapReport(
            from: disk.loadedAt ?? before.takenAt,
            to: Date(),
            changes: Array(diff.changes.prefix(50)),
            bytesAdded: diff.bytesAdded,
            bytesRemoved: diff.bytesRemoved
        )
        disk.loadedAt = nil
    }

    /// Puts us back in the folder we were in.
    ///
    /// A refresh normally only appends, so a node number survives it — but
    /// compaction renumbers everything, and the folder may also have been
    /// deleted while we were standing in it. Re-finding it by path covers all
    /// three, and falling back to the root is the honest answer when the
    /// folder is simply not there any more.
    /// Re-finds where somebody was standing, by path.
    ///
    /// Node numbers do not survive a rescan and compaction renumbers
    /// everything, so the folder somebody had open is looked up again by name.
    /// Falling back to the root is the honest answer when it is simply gone.
    ///
    /// Used after a refresh and after adopting the agent's index, which had a
    /// second copy of this that differed in one line — it kept the map it
    /// built, and this one threw it away.
    func restoreLocation(_ path: String?, in disk: Disk) {
        guard query.scope != 0, let path, let inventory = disk.inventory else {
            query.scope = 0
            return
        }
        let index = disk.childIndex ?? ChildIndex(inventory)
        disk.childIndex = index
        guard let node = index.node(for: path, in: inventory),
              InventoryQuery.isNavigable(node, in: inventory) else {
            query.scope = 0
            return
        }
        query.scope = node
    }

    // MARK: - Scanning

    func scan(_ disk: Disk) async {
        guard let root = disk.accessURL, disk.volume.isMounted else { return }
        disk.scanToken?.cancel()
        let token = ScanToken()
        disk.scanToken = token
        disk.phase = .reading(entries: 0, directory: root.lastPathComponent)
        disk.beginScan()
        disk.failure = nil

        let identity = disk.identity
        let options = scanOptions(for: disk)
        let outcome = await ScanService.scan(root: root, options: options, token: token) { progress in
            Task { @MainActor [weak self] in
                guard let disk = self?.disks.first(where: { $0.identity == identity }),
                      disk.scanToken === token else { return }
                disk.phase = .reading(
                    entries: progress.entries,
                    directory: progress.currentDirectory
                )
                disk.noteProgress(entries: progress.entries)
            }
        }

        // Another scan took the disk while this one ran; it owns `phase` now.
        guard disk.scanToken === token else { return }
        if case .success(let result) = outcome, result.isUsable {
            disk.endScan(entries: result.inventory.count)
        }
        disk.phase = nil
        disk.scanToken = nil
        switch outcome {
        case .success(let result):
            guard result.isUsable else { return }
            // A disk larger than the limit in Settings is indexed as far as
            // the limit and said to be partial. Throwing it away instead left
            // somebody with an empty window, no error, and a settings screen
            // promising the scan would "stop and say so".
            disk.stoppedAtEntryLimit = result.reachedEntryLimit
            disk.inventory = result.inventory
            leaveSiftIfRenumbered(disk)
            closeTheGap(for: disk)
            disk.childIndex = await ScanService.childIndex(of: result.inventory)
            disk.twins = nil
            disk.filesUpdatedAt = Date()
            review.clear()
            // Node numbers all moved, so wherever we were is gone with them.
            if selectedDisk === disk { query.scope = 0 }
            runQuery()
            startWatching(disk)
            captureSnapshotIfNeeded(for: disk)
            await saveIndex(for: disk, force: true)
        case .failure(let failure):
            disk.failure = failure.isPermissionDenied
                ? "DiskBop couldn't open this folder. Choose it again to allow access."
                : "Couldn't read this folder: \(failure.reason)."
            disk.accessURL = failure.isPermissionDenied ? nil : disk.accessURL
        }
        await refreshCapacity(of: disk)

        // Anything that changed while the scan was running waited for it.
        if pendingChanges[identity]?.isEmpty == false { scheduleRefresh(for: identity) }
    }
}
