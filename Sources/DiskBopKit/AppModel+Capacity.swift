//
//  AppModel+Capacity.swift
//  DiskBop
//
//  How much room each disk has, remembered, and what that says about next
//  week. Nothing here has a timer of its own: a reading is filed when one was
//  taken anyway.
//

import Foundation
import DiskBopCore

@MainActor
extension AppModel {

    func refreshCapacities(includingExternal: Bool) async {
        for disk in disks where disk.isWatching || includingExternal {
            guard disk.volume.isMounted else { continue }
            if !includingExternal, disk.volume.connection != .internalDisk { continue }
            await refreshCapacity(of: disk)
        }
    }

    func refreshCapacity(of disk: Disk) async {
        guard let url = disk.volume.url else { return }
        guard let reading = await ScanService.readCapacity(of: url) else { return }
        disk.capacity = reading
        record(reading, for: disk)
        captureSnapshotIfNeeded(for: disk)
        saveRecords()
    }

    /// Takes today's directory snapshot if today has not got one.
    ///
    /// Called after a scan or a refresh, and on the capacity tick — never on a
    /// timer of its own. Skipped while file updates are paused, because a
    /// history of a disk nobody is reading would be a record of nothing.
    /// Encrypted disks keep theirs in memory and lose it when they lock.
    func captureSnapshotIfNeeded(for disk: Disk, now: Date = Date()) {
        guard settings.keepsHistory, disk.inventory != nil, !disk.arePausedFileUpdates else {
            return
        }
        let today = Calendar.current.startOfDay(for: now)
        if let last = disk.lastSnapshotDay, last >= today { return }
        guard let inventory = disk.inventory else { return }

        disk.lastSnapshotDay = today
        let snapshot = DirectorySnapshot(of: inventory, takenAt: now)

        guard !disk.volume.isEncrypted else {
            // Seven in memory, gone when the disk locks (rule 6).
            disk.memorySnapshots.append(snapshot)
            if disk.memorySnapshots.count > 7 { disk.memorySnapshots.removeFirst() }
            return
        }
        let identity = disk.identity
        Task.detached(priority: .background) { HistoryStore.save(snapshot, for: identity) }
    }

    /// The days of history a disk has, newest first.
    ///
    /// Snapshots held in memory win: that is how an encrypted disk's history
    /// works, and it is what the rendered screens are fed from.
    func historyDays(for disk: Disk) -> [Date] {
        guard disk.memorySnapshots.isEmpty else {
            return disk.memorySnapshots.map(\.takenAt).sorted(by: >)
        }
        guard !disk.volume.isEncrypted else { return [] }
        return HistoryStore.snapshotDays(for: disk.identity)
    }

    func snapshot(_ day: Date, for disk: Disk) -> DirectorySnapshot? {
        if let held = disk.memorySnapshots.first(
            where: { Calendar.current.isDate($0.takenAt, inSameDayAs: day) }
        ) {
            return held
        }
        guard !disk.volume.isEncrypted else { return nil }
        return HistoryStore.loadSnapshot(day, for: disk.identity)
    }

    /// The days somebody named and asked to keep.
    func pins(for disk: Disk) -> [HistoryStore.Pin] {
        guard !disk.volume.isEncrypted else { return [] }
        return HistoryStore.loadPins(for: disk.identity).sorted { $0.day > $1.day }
    }

    /// Writes today's snapshot now and keeps it, whatever retention says.
    ///
    /// Never for an encrypted disk, whose history lives in memory and goes
    /// when the disk locks — a pin there would be a promise DiskBop cannot
    /// keep.
    func pinToday(named name: String, on disk: Disk, now: Date = Date()) {
        guard !disk.volume.isEncrypted, let inventory = disk.inventory else { return }
        var pins = HistoryStore.loadPins(for: disk.identity)
        guard pins.count < HistoryStore.maximumPins else { return }
        let day = Calendar.current.startOfDay(for: now)
        let snapshot = DirectorySnapshot(of: inventory, takenAt: now)
        HistoryStore.save(snapshot, for: disk.identity)
        disk.lastSnapshotDay = day
        pins.removeAll { $0.day == day }
        pins.append(HistoryStore.Pin(day: day, name: name))
        HistoryStore.save(pins, for: disk.identity)
    }

    /// The recap, built from whatever history this disk actually has.
    func yearInFiles(for disk: Disk) -> YearInFiles.Recap? {
        let days = historyDays(for: disk)
        let snapshots = days.compactMap { snapshot($0, for: disk) }
        return YearInFiles.recap(
            snapshots: snapshots,
            changes: disk.changeLog,
            inventory: disk.inventory
        )
    }

    /// Opens a disk on the screen that explains a notice: what changed.
    func openChanges(forDiskWithIdentity identity: VolumeIdentity) {
        guard disks.contains(where: { $0.identity == identity }) else { return }
        select(.disk(identity))
        tab = .changes
    }

    /// What is doing the filling, when one folder is most of it.
    ///
    /// Costs two snapshot loads and a diff, so it is worked out when the
    /// weather line is drawn rather than on every capacity reading.
    func attribution(for disk: Disk, now: Date = Date()) -> WeatherAttribution.Attribution? {
        guard disk.weather.band == .filling || disk.weather.band == .fillingFast else {
            return nil
        }
        let days = historyDays(for: disk).prefix(Int(Weather.windowDays) + 1)
        let snapshots = days.compactMap { snapshot($0, for: disk) }
        guard snapshots.count >= 2 else { return nil }

        // Named only when the disk is not what was authorised: the forecast is
        // about the disk, the attribution is only about what could be seen.
        let scopeName: String? = {
            guard let access = disk.accessURL, let volume = disk.volume.url else { return nil }
            guard access.standardizedFileURL != volume.standardizedFileURL else { return nil }
            return access.lastPathComponent
        }()

        return WeatherAttribution.of(snapshots, scopeName: scopeName, now: now)
    }

    /// One notice, at most once a day per disk, and only if asked for.
    func announceFillingFast(_ disk: Disk) {
        guard settings.notifiesWhenFillingFast else { return }
        if let last = disk.lastFillingFastNotice,
           Date().timeIntervalSince(last) < Notices.quietPeriod { return }
        disk.lastFillingFastNotice = Date()
        Notices.fillingFast(
            disk: disk.volume.name,
            identity: disk.identity,
            weather: disk.weather,
            grower: attribution(for: disk)?.name
        )
    }

    /// Files one reading into the disk's log and re-reads the weather from it.
    ///
    /// No timer of its own: this runs only when a reading was taken anyway.
    /// Nothing is written for an encrypted disk.
    func record(_ reading: CapacityReading, for disk: Disk) {
        let changed = disk.capacityLog.append(CapacityPoint(reading))
        guard changed else { return }
        let forecast = Weather.forecast(
            from: disk.capacityLog, now: reading.readAt, isLow: reading.isLow
        )
        let before = disk.weather.band
        let shown = disk.weatherTracker.update(forecast)
        if !disk.volume.isEncrypted, settings.keepsHistory {
            let log = disk.capacityLog
            let identity = disk.identity
            Task.detached(priority: .utility) { HistoryStore.save(log, for: identity) }
        }
        if shown.band == .fillingFast, before != .fillingFast {
            announceFillingFast(disk)
        }
    }
}
