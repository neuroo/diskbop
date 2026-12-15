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

    /// Stops what is running and what is about to run. Cancelling the scan
    /// without dropping the debounce left a refresh to fire a moment after the
    /// user switched updates off, and rewrite the index they had just paused.
    func stopFileUpdates(for disk: Disk) {
        disk.replay?.cancel()
        disk.replay = nil
        disk.watchID = UUID()
        disk.scanToken?.cancel()
        disk.scanToken = nil
        disk.isPassiveScan = false
        disk.phase = nil
        disk.wantsReconciliation = false
        disk.waitingForMemory = false
        disk.pendingBatch = []
        disk.watcher?.stop()
        disk.watcher = nil
        pendingChanges[disk.identity] = nil
        refreshTasks[disk.identity]?.cancel()
        refreshTasks[disk.identity] = nil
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
        // DiskBop's own writes are not news.
        //
        // The index for a large disk is hundreds of megabytes, it lives in the
        // app's container, and the container is inside the home folder someone
        // is most likely to have authorised. Saving it therefore lands inside
        // the watched scope, comes back as a change, and triggers a refresh —
        // which saves the index again. Left in, this rewrites a 273 MB file
        // every few seconds, forever, and it is the one failure the watching
        // design has to rule out by construction rather than by tuning.
        let own = AppSupport.ownPath
        let paths = changes.directories.lazy.filter { !IndexUpkeep.isOwnWrite($0, under: own) }
        enqueue(paths, for: disk)
        if disk.scanToken == nil, disk.wantsReconciliation || pendingChanges[identity]?.isEmpty == false {
            scheduleRefresh(for: identity)
        }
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

    func queueReconciliation(for disk: Disk) {
        guard disk.isWatching, !disk.arePausedFileUpdates, disk.accessURL != nil,
              disk.volume.isMounted, !isAgentKeeping(disk) else { return }
        disk.wantsReconciliation = true
        if disk.scanToken == nil { scheduleRefresh(for: disk.identity) }
    }

    private func drain(_ disk: Disk) {
        let pending = disk.inventory != nil && pendingChanges[disk.identity]?.isEmpty == false
        if disk.wantsReconciliation || pending { scheduleRefresh(for: disk.identity) }
    }

    func scheduleRefresh(for identity: VolumeIdentity) {
        guard !underMemoryPressure, refreshTasks[identity] == nil else { return }
        let wait = disks.first { $0.identity == identity }.map(debounce) ?? .milliseconds(400)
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
            disk.wantsReconciliation = false
            guard disk.isWatching, !disk.arePausedFileUpdates, !isAgentKeeping(disk) else { return }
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
        disk.pendingBatch = []
        guard !token.isCancelled else { return }
        guard disk.inventory?.revision == inventory.revision else {
            enqueue(paths, for: disk)
            return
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
        guard tab != .tools, let node = focusedNode, results.nodes.contains(node),
              let inventory = selectedDisk?.inventory else { return }
        review.toggle(node: node, in: inventory)
    }

    func trashFocused() {
        guard tab != .tools, let node = focusedNode, results.nodes.contains(node) else { return }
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
        guard let disk = selectedDisk, disk.twins != nil, let inventory = disk.inventory,
              node > 0, Int(node) < inventory.count else {
            return nil
        }
        return ReviewCheck(
            inventory: inventory,
            children: disk.childIndex,
            identity: disk.identity,
            name: disk.volume.name,
            twins: twinIndex
        ).twinPhrase(for: node)
    }

    /// Builds the tables the Elsewhere filter needs, off the main thread.
    func prepareTwins() async {
        for disk in disks where disk.twins == nil {
            guard let inventory = disk.inventory else { continue }
            let scope = disk.scopeID
            let table = await ScanService.twinTable(
                of: inventory,
                disk: disk.identity,
                diskName: disk.volume.name,
                lastSeen: disk.volume.isMounted ? nil : disk.lastSeen
            )
            guard !Task.isCancelled, disk.inventory?.revision == inventory.revision,
                  disk.scopeID == scope else { continue }
            disk.twins = table
        }
    }

    /// Opens the folder something used to be in. The file itself is gone; the
    /// place it was is the useful thing left to offer.
    func reveal(parentOf record: FileChange) {
        guard let disk = selectedDisk, let inventory = disk.inventory else { return }
        let index = childIndex(for: disk)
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
        guard !disk.volume.isEncrypted, !disk.volume.isTemporaryImage else { return }
        HistoryWriter.append(changes, to: disk.changeLog, trimmed: trimmed, for: disk.identity)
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
        let index = childIndex(for: disk)
        var remaining = path[...]
        while !remaining.isEmpty {
            if let node = index.node(for: String(remaining), in: inventory),
               InventoryQuery.isNavigable(node, in: inventory) {
                query.scope = node
                return
            }
            guard let slash = remaining.lastIndex(of: "/") else { break }
            remaining = remaining[..<slash]
        }
        query.scope = 0
    }

    func currentFolderPath(on disk: Disk) -> String? {
        guard selectedDisk === disk, let index = disk.inventory, query.scope > 0,
              Int(query.scope) < index.count else { return nil }
        return index.path(of: Int(query.scope))
    }

    // MARK: - Scanning

    func scan(_ disk: Disk, passive: Bool = false) async {
        guard !disk.isEjecting, !disk.isMap, let root = disk.accessURL, disk.volume.isMounted else { return }
        if underMemoryPressure {
            disk.waitingForMemory = true
            if passive { disk.wantsReconciliation = true }
            return
        }
        disk.waitingForMemory = false
        if passive && (disk.scanToken != nil || !disk.isWatching || disk.arePausedFileUpdates) { return }
        preserveInterruptedBatch(on: disk)
        disk.replay?.cancel()
        disk.replay = nil
        disk.scanToken?.cancel()
        let token = ScanToken()
        disk.scanToken = token
        disk.wantsReconciliation = false
        disk.isPassiveScan = passive
        disk.phase = passive ? .catchingUp : .reading(entries: 0, directory: root.lastPathComponent)
        defer {
            if disk.scanToken === token {
                disk.scanToken = nil
                disk.phase = nil
                disk.isPassiveScan = false
                drain(disk)
            }
        }
        disk.beginScan()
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
            await saveIndex(for: disk, force: true)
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
        // A disk larger than the limit in Settings is indexed as far as
        // the limit and said to be partial. Throwing it away instead left
        // somebody with an empty window, no error, and a settings screen
        // promising the scan would "stop and say so".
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
