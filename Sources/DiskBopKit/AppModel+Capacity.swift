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
        let targets = disks.filter {
            $0.volume.isMounted && !$0.isMap
                && (includingExternal || ($0.isWatching && $0.volume.connection == .internalDisk))
        }
        await refreshCapacities(of: targets)
    }

    /// A slow external volume must not delay readings for other disks.
    func refreshCapacities(of targets: [Disk]) async {
        await withTaskGroup(of: Void.self) { group in
            for disk in targets {
                group.addTask { await self.refreshCapacity(of: disk) }
            }
        }
    }

    func refreshCapacity(of disk: Disk) async {
        guard !disk.isEjecting, !disk.isMap, !disk.capacityInFlight, !Task.isCancelled,
              let url = disk.volume.url else { return }
        disk.capacityInFlight = true
        let scope = disk.scopeID
        defer { if disk.scopeID == scope { disk.capacityInFlight = false } }
        guard let reading = await ScanService.readCapacity(of: url),
              reading.total > 0, reading.available >= 0,
              disk.scopeID == scope, disk.volume.url == url,
              disk.capacity?.readAt ?? .distantPast <= reading.readAt else { return }
        disk.capacity = reading
        record(reading, for: disk)
        if disk.isWatching { captureSnapshotIfNeeded(for: disk) }
        if disk.isWatching || disk.bookmark != nil { saveRecords() }
    }

    /// Opens a disk on the screen that explains a notice: what changed.
    func openChanges(forDiskWithIdentity identity: VolumeIdentity) {
        guard let disk = disks.first(where: { $0.identity == identity && !$0.isMap }) else { return }
        select(.disk(identity))
        tab = disk.inventory == nil ? .space : .changes
    }

    /// What is doing the filling, when one folder is most of it.
    ///
    /// Costs two snapshot loads and a diff, so it is worked out when the
    /// weather line is drawn rather than on every capacity reading.
    func attribution(for disk: Disk, now: Date = Date()) async -> WeatherAttribution.Attribution? {
        guard disk.weather.band == .filling || disk.weather.band == .fillingFast else {
            return nil
        }
        guard !disk.isMap, disk.volume.isMounted,
              !disk.volume.isEncrypted || !disk.memorySnapshots.isEmpty else { return nil }
        let reader = HistoryReader(disk)
        let root = disk.inventory?.rootPath
        let scope = disk.scopeID

        // Named only when the disk is not what was authorised: the forecast is
        // about the disk, the attribution is only about what could be seen.
        let scopeName: String? = {
            guard let access = disk.accessURL, let volume = disk.volume.url else { return nil }
            guard access.standardizedFileURL != volume.standardizedFileURL else { return nil }
            return access.lastPathComponent
        }()

        let result = await reader.attribution(root: root, scopeName: scopeName, now: now)
        return !Task.isCancelled && disk.scopeID == scope ? result : nil
    }

    /// Handle an absolute low reading even if the trend has too few samples
    /// or the last sample was less than five minutes ago. Prefer that warning
    /// if both conditions apply and share a single quiet period across them.
    private func checkSpace(_ reading: CapacityReading, for disk: Disk, justFilling: Bool) {
        guard disk.isWatching, disk.volume.isMounted, !disk.isMap else { return }
        let now = reading.readAt
        let last = max(disk.lastLowSpaceNotice ?? .distantPast, disk.lastFillingFastNotice ?? .distantPast)
        guard now.timeIntervalSince(last) >= Notices.quietPeriod else { return }
        let reason: SpaceNotice.Reason
        let detail: String
        if reading.isLow, settings.notifiesWhenLow {
            reason = .lowSpace
            detail = "Less than 10% remains."
            disk.lastLowSpaceNotice = now
        } else if justFilling, settings.notifiesWhenFillingFast {
            reason = .fillingFast
            detail = disk.weather.roomPhrase.map { "At this week’s rate, \($0) of room remains." }
                ?? "Available space is shrinking quickly."
            disk.lastFillingFastNotice = now
        } else {
            return
        }
        let free = "\(ByteText.short(reading.available)) free of \(ByteText.short(reading.total))."
        postSpaceNotice(SpaceNotice(
            reason: reason, disk: disk.volume.name, identity: disk.identity, body: "\(free) \(detail)"
        ))
    }

    /// Files one reading into the disk's log and re-reads the weather from it.
    ///
    /// No timer of its own: this runs only when a reading was taken anyway.
    /// Nothing is written for an encrypted disk.
    func record(_ reading: CapacityReading, for disk: Disk) {
        guard !disk.isMap, !disk.volume.isTemporaryImage,
              reading.total > 0, reading.available >= 0 else { return }
        guard disk.capacityLog.append(CapacityPoint(reading)) else {
            checkSpace(reading, for: disk, justFilling: false)
            return
        }
        let forecast = Weather.forecast(
            from: disk.capacityLog, now: reading.readAt, isLow: reading.isLow
        )
        let before = disk.weather.band
        let shown = disk.weatherTracker.update(forecast)
        if disk.isWatching, !disk.volume.isEncrypted, settings.keepsHistory {
            HistoryWriter.save(disk.capacityLog, for: disk.identity)
        }
        checkSpace(reading, for: disk, justFilling: shown.band == .fillingFast && before != .fillingFast)
    }
}
