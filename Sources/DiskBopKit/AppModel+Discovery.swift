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
        for volume in volumes {
            let disk = byIdentity.removeValue(forKey: volume.identity)
                ?? records[volume.identity]?.rememberedDisk()
                ?? Disk(volume: volume)
            // What the owner wrote about a disk survives it being plugged in.
            if disk.note.isEmpty, let note = records[volume.identity]?.note { disk.note = note }
            if disk.allowances.isEmpty, let given = records[volume.identity]?.allowances {
                disk.allowances = given
            }
            disk.volume = volume
            disk.lastSeen = Date()
            updated.append(disk)
        }
        return updated
    }

    func refreshVolumes(readCapacity: Bool) async {
        guard !isDiscovering else { return }
        isDiscovering = true
        defer { isDiscovering = false }

        let found = await ScanService.discoverVolumes()
        let records = loadRecords()
        var byIdentity: [VolumeIdentity: Disk] = [:]
        for disk in disks { byIdentity[disk.identity] = disk }

        var updated = merge(found.mounted + found.locked, with: &byIdentity, records: records)

        // Disks that are remembered but not here keep their card, showing what
        // was true when they were last connected.
        for (identity, record) in records where !updated.contains(where: { $0.identity == identity }) {
            let disk = byIdentity.removeValue(forKey: identity) ?? record.rememberedDisk()
            disk.volume = record.rememberedDisk().volume
            release(disk)
            updated.append(disk)
        }

        updated.append(contentsOf: disks.filter(\.isMap))
        disks = updated.sorted { left, right in
            if left.isMap != right.isMap { return right.isMap }
            if left.volume.isRoot != right.volume.isRoot { return left.volume.isRoot }
            if left.volume.isMounted != right.volume.isMounted { return left.volume.isMounted }
            return left.volume.name.localizedStandardCompare(right.volume.name) == .orderedAscending
        }
        isReady = true

        for disk in disks {
            restoreAccess(for: disk)
            // A copy that was interrupted left a part file behind; this is the
            // moment to clear it, before anybody sees it.
            if disk.volume.isMounted { OffloadJournal.sweepIfNeeded(for: disk.identity) }
            // A disk that has come back has no watcher — it was let go when it
            // went away — and nothing else would ever start one, so it would
            // sit there saying "Watching" while its index quietly went stale.
            if disk.isWatching { startWatching(disk) }
            if readCapacity { await refreshCapacity(of: disk) }
        }
        restoreHistory()
        await restoreIndexes()
    }

    /// Lets go of everything that belonged to a mounted disk.
    ///
    /// The path is dead, so a scan still walking it is walking nothing; the
    /// security-scoped grant is a kernel resource and has to be handed back;
    /// and the authorised URL has to go, or the bookmark is never re-resolved
    /// and a disk that comes back at a different mount point never works
    /// again.
    private func release(_ disk: Disk) {
        disk.scanToken?.cancel()
        disk.scanToken = nil
        disk.phase = nil
        disk.watcher?.stop()
        disk.watcher = nil
        disk.grant?.release()
        disk.grant = nil
        disk.accessURL = nil
        pendingChanges[disk.identity] = nil
        refreshTasks[disk.identity]?.cancel()
        refreshTasks[disk.identity] = nil

        // An encrypted disk keeps everything about its files in memory, and
        // this is the moment it goes: its history, its change log and what
        // Spotlight said about its photos (rule 6).
        guard disk.volume.isEncrypted else { return }
        disk.memorySnapshots.removeAll()
        disk.changeLog = ChangeLog()
        disk.activity.clear()
        dropMediaTable(for: disk)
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
        return options
    }

    /// Test seams. Both call the real thing; neither exists to change it.
    func releaseForTesting(_ disk: Disk) { release(disk) }

    func hasScheduledWorkForTesting(_ disk: Disk) -> Bool {
        refreshTasks[disk.identity] != nil || pendingChanges[disk.identity]?.isEmpty == false
    }
}
