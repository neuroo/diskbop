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
        let records = DiskRecord.read(from: url)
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
    /// **This is the same failure class as the 273 MB index loop**, arrived at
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
        guard let data = try? encoder.encode(disks.map(DiskRecord.init)) else { return }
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
        guard !disk.volume.isEncrypted,
              let inventory = disk.inventory,
              let url = AppSupport.indexFile(for: disk.identity.rawValue) else { return }
        if !force, let last = disk.indexSavedAt,
           Date().timeIntervalSince(last) < Self.indexSaveInterval {
            return
        }
        disk.indexSavedAt = Date()
        // Behind the throttle, not in front of it. `filesUpdatedAt` moves on
        // every refresh that finds anything, so writing the records first made
        // `disks.json` a per-burst write however little it had to say — and
        // that file is the one launchd watches. The card's "updated 2 minutes
        // ago" does not need saving more often than the index it describes.
        saveRecords()
        await ScanService.saveIndex(inventory, to: url)
    }

    /// Writes every index worth writing, here, before the process goes.
    ///
    /// `applicationWillTerminate` used to start a `Task` per disk and return.
    /// The process exits at the end of that function, so those tasks were
    /// almost never run and the save that exists to make the next launch fast
    /// was, in practice, not happening. This writes on the calling thread —
    /// `ScanService.saveIndex` hops to another one and waits on a continuation
    /// nobody will be alive to resume.
    ///
    /// **Disks the agent is keeping are skipped.** Its copy has been kept
    /// current while the window was closed, so it is the newer one; writing
    /// ours over it means the agent adopts our older view of the disk at its
    /// next wake and quietly loses everything that changed in between.
    func saveIndexesNow() {
        saveRecords()
        for disk in disks {
            guard !disk.volume.isEncrypted,
                  let inventory = disk.inventory,
                  !agent.isKeeping(disk.identity),
                  let url = AppSupport.indexFile(for: disk.identity.rawValue) else { continue }
            try? InventorySnapshot.write(inventory, to: url)
            disk.indexSavedAt = Date()
        }
    }

    private static let indexSaveInterval: TimeInterval = 60

    /// Brings back what each disk remembered: its capacity log, and from it
    /// the weather, so a card is not blank for five minutes after launch.
    func restoreHistory() {
        for disk in disks where !disk.volume.isEncrypted {
            // The week of file-level changes, so "what disappeared" survives a
            // relaunch rather than starting empty every morning.
            if disk.changeLog.isEmpty {
                disk.changeLog = HistoryStore.loadChangeLog(for: disk.identity)
            }
            guard disk.capacityLog.isEmpty else { continue }
            let log = HistoryStore.loadCapacityLog(for: disk.identity)
            guard !log.isEmpty else { continue }
            disk.capacityLog = log
            let forecast = Weather.forecast(
                from: log, now: Date(), isLow: disk.capacity?.isLow ?? false
            )
            // Shown straight away rather than made to earn three readings:
            // this is what was on screen when the app last ran.
            disk.weatherTracker = WeatherTracker(shown: forecast)
        }
    }

    func restoreIndexes() async {
        for disk in disks where disk.inventory == nil && !disk.volume.isEncrypted {
            guard let url = AppSupport.indexFile(for: disk.identity.rawValue),
                  FileManager.default.fileExists(atPath: url.path(percentEncoded: false)),
                  let inventory = await ScanService.loadIndex(from: url) else { continue }
            disk.inventory = inventory
            // Kept until the first reconciliation, which is what turns it into
            // "changed while DiskBop wasn't running".
            let written = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate
            disk.loadedSnapshot = DirectorySnapshot(of: inventory, takenAt: written ?? Date())
            disk.loadedAt = written
            // And what Spotlight told us about its photos last time, so the
            // Reel opens with dates taken rather than asking again.
            loadMediaTable(for: disk)
            if disk.isWatching, disk.volume.isMounted, disk.accessURL != nil {
                startWatching(disk)
            }
        }
        runQuery()
    }
}
