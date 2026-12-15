//
//  AppModel+History.swift
//  DiskBopKit
//

import Foundation
import DiskBopCore

extension AppModel {
    /// An encrypted volume's daily snapshots never leave memory. Only
    /// small ones are cheap enough to build immediately on the main actor.
    func captureSnapshotIfNeeded(for disk: Disk, now: Date = Date()) {
        guard !disk.isMap, !disk.volume.isTemporaryImage, settings.keepsHistory, !disk.arePausedFileUpdates,
              let inventory = disk.inventory else { return }
        let day = Calendar.current.startOfDay(for: now)
        if let last = disk.lastSnapshotDay, last >= day { return }
        disk.lastSnapshotDay = day
        let scope = disk.scopeID
        disk.snapshotTask?.cancel()
        if disk.volume.isEncrypted && inventory.count < 25_000 {
            keep(DirectorySnapshot(of: inventory, takenAt: now), in: disk)
            return
        }
        let encrypted = disk.volume.isEncrypted
        disk.snapshotTask = Task(priority: .utility) { [weak self, weak disk] in
            guard let disk, !Task.isCancelled else { return }
            defer { if !Task.isCancelled { disk.snapshotTask = nil } }
            let snapshot = await ScanService.snapshot(of: inventory, at: now)
            guard !Task.isCancelled, let self, disk.scopeID == scope, self.settings.keepsHistory,
                  disk.volume.isEncrypted == encrypted else { return }
            if encrypted {
                self.keep(snapshot, in: disk)
                return
            }
            let prepared = await Self.prepareSnapshot(snapshot, for: disk.identity)
            guard !Task.isCancelled, disk.scopeID == scope, !disk.volume.isEncrypted,
                  self.settings.keepsHistory else { return }
            if let prepared, (try? prepared.commit()) != nil {
                disk.historyRevision &+= 1
                await Self.retainHistory(for: disk.identity)
            } else {
                disk.lastSnapshotDay = nil
            }
        }
    }

    private func keep(_ snapshot: DirectorySnapshot, in disk: Disk) {
        disk.memorySnapshots.append(snapshot)
        if disk.memorySnapshots.count > 7 { disk.memorySnapshots.removeFirst() }
        disk.historyRevision &+= 1
    }

    nonisolated private static func prepareSnapshot(
        _ snapshot: DirectorySnapshot, for identity: VolumeIdentity
    ) async -> InventorySnapshot.Pending? {
        guard !Task.isCancelled, let url = HistoryStore.snapshotFile(snapshot.takenAt, for: identity)
        else { return nil }
        return try? InventorySnapshot.prepareData(snapshot.encoded(), for: url)
    }

    nonisolated private static func retainHistory(for identity: VolumeIdentity) async {
        guard !Task.isCancelled else { return }
        HistoryStore.retain(for: identity, pins: Set(HistoryStore.loadPins(for: identity).map(\.day)))
    }

    /// Check that the selected disk is still the same before publishing a
    /// new snapshot and its pin. Keep the sheet open if the write failed.
    func pinToday(named name: String, on disk: Disk, now: Date = Date()) async -> Bool {
        guard !disk.volume.isEncrypted, !disk.volume.isTemporaryImage, !disk.isMap,
              let inventory = disk.inventory else { return false }
        let day = Calendar.current.startOfDay(for: now)
        let scope = disk.scopeID
        let history = disk.historyLoadID
        let snapshot = await ScanService.snapshot(of: inventory, at: now)
        guard !Task.isCancelled, let prepared = await Self.prepareSnapshot(snapshot, for: disk.identity),
              disk.scopeID == scope, disk.historyLoadID == history,
              !disk.volume.isEncrypted else { return false }
        var pins = HistoryStore.loadPins(for: disk.identity)
        pins.removeAll { $0.day == day }
        guard pins.count < HistoryStore.maximumPins, (try? prepared.commit()) != nil else { return false }
        disk.snapshotTask?.cancel()
        disk.snapshotTask = nil
        disk.lastSnapshotDay = day
        pins.append(HistoryStore.Pin(day: day, name: name))
        let saved = HistoryStore.save(pins, for: disk.identity)
        disk.historyRevision &+= 1
        await Self.retainHistory(for: disk.identity)
        return saved
    }

    func forgetAllHistory() {
        for disk in disks where !disk.isMap { clearHistory(on: disk) }
        HistoryWriter.forgetEverything()
    }

    /// The Storage pane forgets the stored copy. Explicitly stop watching
    /// so the next filesystem event cannot recreate it in the background.
    func forgetStoredData(for identity: VolumeIdentity) {
        guard let disk = disks.first(where: { $0.identity == identity && !$0.isMap }) else {
            StoredState.forget(identity)
            return
        }
        forget(disk)
    }

    /// No history load may finish after forgetting a disk or its history.
    func cancelHistoryWork(on disk: Disk) {
        disk.historyLoadID = UUID()
        disk.changeReader?.cancel()
        disk.changeReader = nil
        disk.gapTask?.cancel()
        disk.gapTask = nil
        if disk.snapshotTask != nil {
            disk.snapshotTask?.cancel()
            disk.snapshotTask = nil
            disk.lastSnapshotDay = nil
        }
    }

    func clearHistory(on disk: Disk) {
        cancelHistoryWork(on: disk)
        disk.capacityLog = CapacityLog()
        disk.weatherTracker = WeatherTracker()
        disk.activity.clear()
        disk.gap = nil
        disk.loadedSnapshot = nil
        disk.loadedAt = nil
        disk.changeLog = ChangeLog()
        disk.memorySnapshots = []
        disk.lastSnapshotDay = nil
        disk.hasLoadedHistory = true
        disk.hasLoadedChanges = true
        disk.historyRevision &+= 1
        if selectedDisk === disk { comparisonDay = nil }
    }
}
