//
//  AppModel+Discovery.swift
//  DiskBop
//
//  Finding disks, and keeping the list of them honest when one is plugged in,
//  unplugged, or turns out to be the same disk under a new name.
//

import Foundation
import DiskBopCore

@MainActor
extension AppModel {

    // MARK: - Discovery

    /// Matches what was found against what was already on screen and what was
    /// remembered, so a disk being plugged in keeps its note, its allowances
    /// and everything else somebody wrote about it.
    private func merge(
        _ volumes: [DiscoveredVolume],
        with byIdentity: inout [VolumeIdentity: Disk],
        records: [VolumeIdentity: DiskRecord]
    ) -> [Disk] {
        var updated: [Disk] = []
        var seen = Set<VolumeIdentity>()
        for volume in volumes where seen.insert(volume.identity).inserted {
            let disk = byIdentity.removeValue(forKey: volume.identity)
                ?? records[volume.identity]?.rememberedDisk()
                ?? Disk(volume: volume)
            // What the owner wrote about a disk survives it being plugged in.
            if disk.note.isEmpty, let note = records[volume.identity]?.note { disk.note = note }
            if !volume.isEncrypted, disk.allowances.isEmpty,
               let given = records[volume.identity]?.allowances {
                disk.allowances = given
            }
            let changedMount = disk.volume.isMounted && disk.volume.url != volume.url
            let becameEncrypted = !disk.volume.isEncrypted && volume.isEncrypted
            disk.volume = volume
            disk.isRememberedOnly = false
            if !volume.isMounted || changedMount || becameEncrypted { release(disk) }
            disk.lastSeen = Date()
            updated.append(disk)
        }
        return updated
    }

    func refreshVolumes(readCapacity: Bool) async {
        wantsCapacity = wantsCapacity || readCapacity
        if isDiscovering {
            discoveryRequested = true
            return
        }
        isDiscovering = true
        defer { isDiscovering = false }
        repeat {
            discoveryRequested = false
            let capacity = wantsCapacity
            wantsCapacity = false
            let found = await ScanService.discoverVolumes()
            await applyVolumes(found.mounted + found.locked, readCapacity: capacity)
        } while discoveryRequested
    }

    private func retainedRecords(
        for found: [DiscoveredVolume]
    ) -> ([VolumeIdentity: DiskRecord], Bool) {
        let saved = loadRecords()
        // A previous version may have saved the image as an external SSD.
        // Once its device type is known, never resurrect that record.
        let temporary = Set((found + disks.map(\.volume)).filter(\.isTemporaryImage).map(\.identity))
        var records = saved.filter { !temporary.contains($0.key) }
        var recordsChanged = records.count != saved.count
        let present = Set(found.map(\.identity))
        // Finder can unmount a drive before its first capacity read or
        // before any action has caused us to save its record.
        for disk in disks where !disk.isMap && disk.volume.isMounted
            && !present.contains(disk.identity) && !temporary.contains(disk.identity) {
            records[disk.identity] = DiskRecord(disk)
            recordsChanged = true
        }
        return (records, recordsChanged)
    }

    func applyVolumes(_ found: [DiscoveredVolume], readCapacity: Bool) async {
        let (records, recordsChanged) = retainedRecords(for: found)
        var byIdentity: [VolumeIdentity: Disk] = [:]
        for disk in disks where !disk.isMap { byIdentity[disk.identity] = disk }
        let watched = Set(byIdentity.values.filter { $0.watcher != nil }.map(\.identity))
        var updated = merge(found, with: &byIdentity, records: records)

        // Disks that are remembered but not here keep their card, showing what
        // was true when they were last connected.
        for (identity, record) in records where !updated.contains(where: { $0.identity == identity }) {
            let disk = byIdentity.removeValue(forKey: identity) ?? record.rememberedDisk()
            let wasMounted = disk.volume.isMounted
            disk.volume = record.rememberedDisk().volume
            disk.isRememberedOnly = true
            if wasMounted || disk.volume.isEncrypted || !settings.keepsIndexesForDisconnectedDisks {
                release(disk)
            }
            updated.append(disk)
        }

        for disk in byIdentity.values { release(disk) }
        updated.append(contentsOf: disks.filter(\.isMap))
        disks = updated.sorted { left, right in
            if left.isMap != right.isMap { return right.isMap }
            if left.volume.isRoot != right.volume.isRoot { return left.volume.isRoot }
            if left.volume.isMounted != right.volume.isMounted { return left.volume.isMounted }
            return left.volume.name.localizedStandardCompare(right.volume.name) == .orderedAscending
        }
        if recordsChanged { saveRecords() }
        isReady = true
        scheduleCapacityChecks()
        for disk in disks where !disk.isMap && disk.volume.isMounted { resume(disk) }
        async let indexes: Void = restoreIndexes()
        await restoreHistory()
        async let readings: Void = readCapacity ? refreshCapacities(includingExternal: true) : ()
        await indexes
        runQuery()
        for disk in disks where !disk.isMap && disk.volume.isMounted {
            if !watched.contains(disk.identity), disk.watcher != nil {
                catchUpWhileAway(disk)
            }
        }
        await readings
        if case .disk = route, selectedDisk == nil { select(.disks) }
    }

    private func resume(_ disk: Disk) {
        guard !disk.isEjecting else { return }
        if disk.volume.isTemporaryImage {
            disk.isWatching = false
            disk.bookmark = nil
            return
        }
        restoreAccess(for: disk)
        scheduleRecovery(on: disk)
        if disk.isWatching { startWatching(disk) }
    }

    /// Lets go of everything that belonged to a mounted disk.
    ///
    /// The path is dead, so a scan still walking it is walking nothing; the
    /// security-scoped grant is a kernel resource and has to be handed back;
    /// and the authorised URL has to go, or the bookmark is never re-resolved
    /// and a disk that comes back at a different mount point never works
    /// again.
    func release(_ disk: Disk) {
        // Everything that was reading this disk, not just the scan: a
        // duplicates pass, a read of dates, a copy from it. The path is gone,
        // so all any of them can do now is fail once per file.
        disk.isEjecting = false
        disk.ejectIssue = nil
        disk.recoveryTask?.cancel()
        disk.invalidateTools()
        cancelHistoryWork(on: disk)
        diskWork.stopEverything(on: disk.identity)
        stopFindingDuplicates(on: disk)
        cancelMedia(for: disk)
        stopFileUpdates(for: disk)
        disk.scopeID = UUID()
        disk.grant?.release()
        disk.grant = nil
        disk.accessURL = nil
        disk.failure = nil
        disk.capacityInFlight = false
        if selectedDisk === disk { resetDiskSelection() }
        if disk.volume.isEncrypted || !settings.keepsIndexesForDisconnectedDisks {
            clearFileData(for: disk)
            StoredState.discardIndex(for: disk.identity)
        }
        if disk.volume.isEncrypted {
            disk.allowances = [:]
            disk.overAllowances = []
            disk.capacity = nil
            disk.capacityLog = CapacityLog()
            disk.weatherTracker = WeatherTracker()
        }
    }

    /// The scan options a disk should use, from the media it is on and what
    /// the person asked for. One derivation, so a scan and a refresh cannot
    /// disagree about how hard to work the disk.
    func scanOptions(for disk: Disk, passive: Bool = false) -> ScanOptions {
        var options = ScanOptions.recommended(
            for: disk.volume.mediaKind, intensity: settings.scanIntensity
        )
        options.maximumEntries = settings.maximumEntries
        options.isPassive = passive
        if passive { options.workerCount = min(2, options.workerCount) }
        return options
    }

    /// Test seams. Both call the real thing; neither exists to change it.
    func releaseForTesting(_ disk: Disk) { release(disk) }

    func hasScheduledWorkForTesting(_ disk: Disk) -> Bool {
        refreshTasks[disk.identity] != nil || pendingChanges[disk.identity]?.isEmpty == false
    }
}
