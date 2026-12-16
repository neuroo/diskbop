//
//  AppModel+Storage.swift
//  DiskBop
//
//  What DiskBop keeps between launches, and where.
//

import Foundation
import DiskBopCore

@MainActor
extension AppModel {

    // MARK: - Remembering

    func loadRecords() -> [VolumeIdentity: DiskRecord] {
        guard let url = AppSupport.disksFile() else { return [:] }
        // Read through the same reader the agent uses, so the two can never
        // disagree about what is in the file.
        let records = DiskRecord.read(from: url).filter { !$0.identity.rawValue.hasPrefix("map:") }
        return Dictionary(records.map { ($0.identity, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Brings back every disk map that has been opened, as a disk of its own.
    func restoreMaps() {
        for map in DiskMapService.saved() where !disks.contains(where: {
            $0.isMap && $0.volume.name == map.envelope.diskName
        }) {
            insert(map: diskForMap(map))
        }
    }

    /// Adds a newly opened map.
    func adopt(_ map: DiskMap) {
        let disk = diskForMap(map)
        insert(map: disk)
        select(.disk(disk.identity))
    }

    private func diskForMap(_ map: DiskMap) -> Disk {
        let volume = DiscoveredVolume(
            identity: VolumeIdentity(rawValue: "map:\(map.envelope.diskName):\(map.envelope.from)"),
            url: nil,
            name: map.envelope.diskName,
            connection: .external,
            mediaKind: .unknown,
            format: "",
            isReadOnly: true,
            isEncrypted: false,
            isRoot: false
        )
        let disk = Disk(volume: volume, lastSeen: map.envelope.savedAt)
        disk.mapEnvelope = map.envelope
        disk.inventory = map.inventory
        disk.capacity = CapacityReading(
            total: map.envelope.total,
            available: map.envelope.available,
            purgeable: nil,
            metric: .available,
            readAt: map.envelope.savedAt
        )
        return disk
    }

    /// Writes `disks.json`, but only when it would say something different.
    ///
    /// This is the same failure class as the 273 MB index loop, arrived at
    /// from the other end: the file is small, so nobody thought about how
    /// often it was written — and it is written on every refresh and every
    /// capacity reading. It sits in the folder launchd watches, so each of
    /// those writes was a stopped agent being started again to discover there
    /// was nothing to do. `.sortedKeys` is what makes comparing the bytes a
    /// fair test of whether anything changed.
    func saveRecords() {
        guard let url = AppSupport.disksFile() else { return }
        let encoder = JSONEncoder()
        // Set both, or the dates decode as something else entirely next launch.
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let saved = disks.filter { !$0.isMap && !$0.volume.isTemporaryImage }.map { disk in
            var record = DiskRecord(disk)
            record.maximumEntries = settings.maximumEntries
            return record
        }
        guard let data = try? encoder.encode(saved) else { return }
        lastWrittenRecords = Self.write(data, to: url, ifDifferentFrom: lastWrittenRecords)
    }

    /// Writes `data` only when it would say something different, and hands
    /// back what is on disk now.
    ///
    /// Separated from `saveRecords` so it can be tested against a file of its
    /// own: a test of "does this write too often" that ran against the real
    /// container would be writing the container of an installed copy, which is
    /// how this one started out.
    ///
    /// A failed write leaves the previous bytes in place, so the next attempt
    /// tries again rather than believing a write that did not happen.
    static func write(_ data: Data, to url: URL, ifDifferentFrom previous: Data?) -> Data? {
        guard data != previous else { return previous }
        do {
            try data.write(to: url, options: .atomic)
            return data
        } catch {
            return previous
        }
    }

    /// An index is filenames and sizes in the clear. For an encrypted disk
    /// that would leave a readable list of everything on it sitting in the
    /// container after the disk is locked again, so those indexes stay in
    /// memory and go when the app does.
    ///
    /// Written at most once a minute, and again when the app quits. Its only
    /// job is to make the *next launch* fast, so rewriting hundreds of
    /// megabytes on every burst of changes buys nothing and costs real writes.
    func saveIndex(for disk: Disk, force: Bool = false) async {
        guard !disk.volume.isTemporaryImage, !disk.volume.isEncrypted, !disk.isMap, disk.volume.isMounted,
              let inventory = disk.inventory, disk.includes(inventory),
              !isAgentKeeping(disk),
              let url = AppSupport.indexFile(for: disk.identity.rawValue) else { return }
        if !force, let last = disk.indexSavedAt {
            let delay = IndexUpkeep.indexSaveInterval - Date().timeIntervalSince(last)
            if delay > 0 {
                if disk.lastSavedRevision != inventory.revision { scheduleIndexSave(for: disk, after: delay) }
                return
            }
        }
        disk.cancelIndexSave()
        let scope = disk.scopeID
        guard let pending = await ScanService.prepareIndex(inventory, to: url),
              !Task.isCancelled, disk.scopeID == scope, disk.volume.isMounted, !disk.volume.isEncrypted,
              !isAgentKeeping(disk), disk.inventory?.revision == inventory.revision else { return }
        do {
            try pending.commit()
            disk.indexSavedAt = Date()
            disk.lastSavedRevision = inventory.revision
            saveRecords()
        } catch {
            disk.failure = "The index couldn’t be saved. You can still browse this scan."
        }
    }

    /// Once the timer expires, let an active scan hand us its latest revision.
    /// Preparing the old one during the scan can waste an entire index write.
    func resumeIndexSaveIfNeeded(for disk: Disk) {
        guard disk.indexSaveDeferred, disk.scanToken == nil, !underMemoryPressure else { return }
        disk.indexSaveDeferred = false
        scheduleIndexSave(for: disk, after: 0)
    }

    /// Save a final quiet batch once. Do not retain a snapshot while waiting.
    private func scheduleIndexSave(for disk: Disk, after delay: TimeInterval) {
        guard disk.indexSaveTask == nil, !disk.indexSaveDeferred,
              disk.isWatching, !disk.arePausedFileUpdates else { return }
        let scope = disk.scopeID
        disk.indexSaveTask = Task { [weak self, weak disk] in
            let wait = min(IndexUpkeep.indexSaveInterval, delay)
            do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            guard !Task.isCancelled, let self, let disk else { return }
            disk.indexSaveTask = nil
            guard disk.scopeID == scope, !disk.isEjecting,
                  disks.contains(where: { $0 === disk }), disk.isWatching, !disk.arePausedFileUpdates,
                  disk.lastSavedRevision != disk.inventory?.revision else { return }
            guard disk.scanToken == nil, !underMemoryPressure else {
                disk.indexSaveDeferred = true
                return
            }
            await saveIndex(for: disk, force: true)
        }
    }

    /// Writes every index worth writing, on the calling thread, before the
    /// process goes.
    ///
    /// Not through `ScanService.prepareIndex`: it hops to another thread and
    /// waits on a continuation nobody will be alive to resume, and
    /// `applicationWillTerminate` returning is the end of the process.
    ///
    /// Disks the agent is keeping are skipped. Its copy was kept current while
    /// the window was closed, so writing ours over it means the agent adopts
    /// our older view at its next wake.
    func saveIndexesNow() {
        saveRecords()
        for disk in disks {
            guard !disk.volume.isTemporaryImage, !disk.isMap, !disk.volume.isEncrypted,
                  disk.volume.isMounted,
                  let inventory = disk.inventory, disk.includes(inventory),
                  disk.lastSavedRevision != inventory.revision, !agent.isKeeping(disk.identity),
                  let url = AppSupport.indexFile(for: disk.identity.rawValue) else { continue }
            guard (try? InventorySnapshot.write(inventory, to: url)) != nil else { continue }
            disk.indexSavedAt = Date()
            disk.lastSavedRevision = inventory.revision
        }
    }

    /// Brings back what each disk remembered: its capacity log, and from it
    /// the weather, so a card is not blank for five minutes after launch.
    func restoreHistory() async {
        for disk in disks where !disk.volume.isEncrypted && !disk.isMap && settings.keepsHistory {
            guard !disk.volume.isTemporaryImage else { continue }
            guard !disk.hasLoadedHistory else { continue }
            let token = disk.historyLoadID
            let history = await Self.previousHistory(disk.identity)
            guard !Task.isCancelled, !disk.volume.isEncrypted, token == disk.historyLoadID,
                  settings.keepsHistory, disks.contains(where: { $0 === disk }) else { continue }
            disk.hasLoadedHistory = true
            if disk.lastSnapshotDay == nil { disk.lastSnapshotDay = history.latest }
            guard disk.capacityLog.isEmpty, !history.capacity.isEmpty else { continue }
            disk.capacityLog = history.capacity
            let forecast = Weather.forecast(
                from: history.capacity, now: Date(), isLow: disk.capacity?.isLow ?? false
            )
            disk.weatherTracker = WeatherTracker(shown: forecast)
        }
    }

    private struct StoredHistory: Sendable {
        let capacity: CapacityLog
        let latest: Date?
    }

    nonisolated private static func previousHistory(
        _ identity: VolumeIdentity
    ) async -> StoredHistory {
        let capacity = HistoryStore.loadCapacityLog(for: identity)
        return StoredHistory(capacity: capacity, latest: HistoryStore.snapshotDays(for: identity).first)
    }

    /// The week of changes can contain two million paths. Only the history
    /// views or the first incremental write need it. Share that first read
    /// across simultaneous consumers and invalidate it on scope changes.
    func loadChangesIfNeeded(on disk: Disk) async {
        guard settings.keepsHistory, !disk.isMap, !disk.volume.isEncrypted, !disk.volume.isTemporaryImage,
              !disk.hasLoadedChanges, disks.contains(where: { $0 === disk }) else { return }
        guard disk.changeLog.isEmpty else {
            disk.hasLoadedChanges = true
            return
        }
        let owner = disk.historyLoadID
        let identity = disk.identity
        let pending = disk.changeReader ?? Task.detached(priority: .utility) {
            var changes = await HistoryWriter.readChanges(for: identity)
            changes.trim(now: Date())
            return changes
        }
        disk.changeReader = pending
        let changes = await pending.value
        guard owner == disk.historyLoadID, !disk.hasLoadedChanges else { return }
        disk.changeReader = nil
        guard settings.keepsHistory, !disk.volume.isEncrypted, !pending.isCancelled,
              disks.contains(where: { $0 === disk }) else { return }
        disk.hasLoadedChanges = true
        if disk.changeLog.isEmpty, !changes.isEmpty { disk.changeLog = changes }
    }

    func applyDisconnectedStoragePreference() {
        guard !settings.keepsIndexesForDisconnectedDisks else { return }
        for disk in disks where !disk.isMap && !disk.volume.isMounted { release(disk) }
        runQuery()
    }

    func restoreIndexes() async {
        for disk in disks where !disk.isMap && disk.inventory == nil && !disk.volume.isEncrypted {
            guard !disk.volume.isTemporaryImage else { continue }
            let scope = disk.scopeID
            let mounted = disk.volume.isMounted
            // Read the date first so an in-flight load cannot claim a newer
            // helper update that arrived after it opened the old file.
            guard mounted ? disk.accessURL != nil : settings.keepsIndexesForDisconnectedDisks,
                  let url = AppSupport.indexFile(for: disk.identity.rawValue),
                  let written = AppSupport.modificationDate(of: url),
                  let inventory = await ScanService.loadIndex(from: url),
                  !mounted || disk.includes(inventory) else { continue }
            async let baseline = ScanService.snapshot(of: inventory, at: written)
            let children = await ScanService.childIndex(of: inventory)
            let snapshot = await baseline
            guard !Task.isCancelled, disk.inventory == nil, !disk.volume.isEncrypted, disk.scopeID == scope,
                  disk.volume.isMounted == mounted, mounted || settings.keepsIndexesForDisconnectedDisks,
                  disks.contains(where: { $0 === disk }) else { continue }
            disk.inventory = inventory
            disk.childIndex = children
            prepareTools(for: disk)
            disk.loadedSnapshot = snapshot
            disk.loadedAt = written
            disk.lastSavedRevision = inventory.revision
            disk.stoppedAtEntryLimit = inventory.stoppedEarly
            disk.filesUpdatedAt = written
            if selectedDisk === disk { runQuery() }
            await loadMediaTable(for: disk)
        }
    }
}
