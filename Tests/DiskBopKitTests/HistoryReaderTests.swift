//
//  HistoryReaderTests.swift
//  DiskBopKitTests
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore
@testable import DiskBopKit

@MainActor
@Suite("Index history, cleanup and restore")
struct HistoryReaderTests {
    private func app(_ tree: FixtureTree, index: Inventory) -> (AppModel, Disk) {
        ModelFixtures.useScratchHome()
        let disk = ModelFixtures.mountedDisk(at: tree.root, name: "history-\(UUID())")
        let app = AppModel(settings: .temporary())
        app.settings.keepsHistory = true
        disk.inventory = index
        disk.childIndex = ChildIndex(index)
        ModelFixtures.showing(disk, in: app)
        return (app, disk)
    }

    private func change(_ number: Int, date: Date, path: String = "/root/a") -> FileChange {
        let name = "clip-\(number).jpg"
        return FileChange(
            noticedAt: date,
            previousCheck: date,
            operation: .removed,
            fileID: UInt64(number),
            parentFileID: 1,
            name: name,
            path: path + "/" + name,
            allocatedSize: 1_000,
            modified: 0
        )
    }

    @Test("Choosing another folder cannot compare unrelated history")
    func location() async throws {
        var tree = try FixtureTree(name: "history-scope")
        defer { tree.remove() }
        try tree.file("data/one", bytes: 42_000)
        let index = try Scan.run(root: tree.root).get().inventory
        let (model, disk) = app(tree, index: index)
        defer { model.stop() }
        let now = Date()
        let before = DirectorySnapshot(of: index, takenAt: now)
        disk.memorySnapshots = [before]
        try tree.file("data/two", bytes: 123_000)
        let current = try Scan.run(root: tree.root).get().inventory
        let page = await HistoryReader(disk).compare(nil, to: current, under: 0, children: nil)
        #expect(page.rows.map(\.name) == ["data"])
        let gap = await HistoryReader.gap(from: before, to: current, since: now)
        #expect(gap?.changes.count == 1)
        #expect(gap?.bytesAdded == current.totalAllocated - index.totalAllocated)
        let other = try Scan.run(root: tree.root.appending(path: "data")).get().inventory
        let different = await HistoryReader(disk).compare(now, to: other, under: 0, children: nil)
        #expect(different.differentLocation)
        #expect(different.comparison == nil)
        let none = await HistoryReader.gap(from: before, to: other, since: now)
        #expect(none == nil)
    }

    @Test("History, pin and week of changes survive re-opening. The recap agrees with full snapshots.")
    func restore() async throws {
        var tree = try FixtureTree(name: "history-restore")
        defer { tree.remove() }
        let now = Date()
        let initial = try Scan.run(root: tree.root).get().inventory
        let (model, disk) = app(tree, index: initial)
        defer { model.stop(); StoredState.forget(disk.identity) }
        var snapshots: [DirectorySnapshot] = []
        for offset in 0..<4 {
            let at = now.addingTimeInterval(Double(offset - 3) * 86_400)
            try tree.file("files/\(offset)", bytes: 200_000)
            let scanned = try Scan.run(root: tree.root).get().inventory
            disk.inventory = scanned
            disk.childIndex = ChildIndex(scanned)
            snapshots.append(DirectorySnapshot(of: scanned, takenAt: at))
            model.captureSnapshotIfNeeded(for: disk, now: at)
            await disk.snapshotTask?.value
        }
        let pinned = await model.pinToday(named: "Before transfer", on: disk, now: now)
        #expect(pinned)
        let records = ChangeLog(records: [change(1, date: now)])
        HistoryStore.save(records, for: disk.identity)
        disk.lastSnapshotDay = nil
        await model.restoreHistory()
        #expect(!disk.hasLoadedChanges)
        #expect(disk.changeLog.isEmpty)
        await model.loadChangesIfNeeded(on: disk)
        #expect(disk.hasLoadedChanges)
        #expect(disk.changeLog.records.count == 1)
        #expect(disk.lastSnapshotDay == Calendar.current.startOfDay(for: now))
        let index = try #require(disk.inventory)
        let reader = HistoryReader(disk)
        let page = await reader.compare(nil, to: index, under: 0, children: disk.childIndex)
        #expect(page.days.count == 4)
        #expect(page.pins.first?.name == "Before transfer")
        let expected = YearInFiles.recap(snapshots: snapshots, changes: records, inventory: index)
        let result = await reader.year(changes: records, inventory: index)
        let recap = try #require(result)
        #expect(recap == expected)
    }

    @Test("The first incremental refresh merges an old log once, even during a history read")
    func loadOnChange() async throws {
        var tree = try FixtureTree(name: "history-first-event")
        defer { tree.remove() }
        try tree.file("first", bytes: 42_000)
        let index = try Scan.run(root: tree.root).get().inventory
        let (model, disk) = app(tree, index: index)
        defer { model.stop(); StoredState.forget(disk.identity) }
        let now = Date()
        let previous = change(1, date: now, path: index.rootPath)
        let log = ChangeLog(records: [previous])
        HistoryStore.save(log, for: disk.identity)
        await model.restoreHistory()
        #expect(!disk.hasLoadedChanges)
        try tree.file("new", bytes: 10_000)
        let event = FileChanges(directories: [index.rootPath], needsFullReconciliation: false)
        model.absorb(event, for: disk.identity)
        async let refresh: Void = model.applyPendingChanges(for: disk.identity)
        async let first: Void = model.loadChangesIfNeeded(on: disk)
        async let second: Void = model.loadChangesIfNeeded(on: disk)
        _ = await (refresh, first, second)
        let saved = await HistoryWriter.readChanges(for: disk.identity)
        #expect(disk.changeLog.records.first == previous)
        #expect(disk.changeLog.records.filter { $0 == previous }.count == 1)
        #expect(disk.changeLog.records.contains { $0.name == "new" && $0.operation == .added })
        #expect(saved == disk.changeLog)
        try tree.file("newer", bytes: 55_000)
        disk.hasLoadedChanges = false
        disk.changeLog = ChangeLog()
        model.absorb(event, for: disk.identity)
        await model.applyPendingChanges(for: disk.identity)
        #expect(disk.hasLoadedChanges)
        #expect(disk.changeLog.records.first == previous)
        #expect(disk.changeLog.records.last?.name == "newer")
        let updated = await HistoryWriter.readChanges(for: disk.identity)
        #expect(updated == disk.changeLog)
    }

    @Test("Clearing a disk invalidates any late history reader")
    func cancelRead() async throws {
        let tree = try FixtureTree(name: "history-cancel")
        defer { tree.remove() }
        let index = try Scan.run(root: tree.root).get().inventory
        let (model, disk) = app(tree, index: index)
        defer { model.stop(); StoredState.forget(disk.identity) }
        let stale = ChangeLog(records: [change(2, date: Date())])
        disk.changeReader = Task {
            try? await Task.sleep(for: .milliseconds(500))
            return stale
        }
        let read = Task { await model.loadChangesIfNeeded(on: disk) }
        await Task.yield()
        model.clearHistory(on: disk)
        await read.value
        #expect(disk.hasLoadedChanges)
        #expect(disk.changeReader == nil)
        #expect(disk.changeLog.isEmpty)
    }

    @Test("Forgetting a disk cancels pending snapshot writes and drains queued history")
    func forget() async throws {
        var tree = try FixtureTree(name: "history-forget")
        defer { tree.remove() }
        try tree.file("photos/art.jpg", bytes: 4_096)
        let index = try Scan.run(root: tree.root).get().inventory
        let (model, disk) = app(tree, index: index)
        defer { model.stop(); StoredState.forget(disk.identity) }
        let dir = try #require(HistoryStore.directory(for: disk.identity))
        let now = Date()
        for number in 0..<50 { model.record([change(number, date: now)], for: disk) }
        model.captureSnapshotIfNeeded(for: disk)
        let pending = disk.snapshotTask
        await model.saveIndex(for: disk)
        let url = try #require(AppSupport.indexFile(for: disk.identity.rawValue))
        #expect(HistoryStore.size(ofTreeAt: url) > 0)
        model.forgetStoredData(for: disk.identity)
        await pending?.value
        #expect(!FileManager.default.fileExists(atPath: dir.path))
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(model.disks.isEmpty)
        #expect(!disk.isWatching)
        #expect(disk.inventory == nil)
        #expect(disk.changeLog.isEmpty)
        #expect(disk.bookmark == nil)
    }

    @Test("Change lookup is bounded, newest first and does not include similarly named folders")
    func bounded() async {
        let now = Date()
        let records = (0..<1_000).map { number in
            change(number, date: now.addingTimeInterval(Double(number)))
        }
        var log = ChangeLog(records: records)
        log.append(contentsOf: [change(1_000, date: now.addingTimeInterval(1_000), path: "/root/aa")])
        let first = await HistoryReader.disappeared(in: log, under: "/root/a", search: "")
        #expect(first.count == 200)
        #expect(first.first?.fileID == 999)
        let few = await HistoryReader.disappeared(in: log, under: "/root/a", search: "CLIP-1", limit: 3)
        #expect(few.map(\.fileID) == [199, 198, 197])
    }

    @Test("Disabling offline lists takes effect for disks already disconnected")
    func disconnected() async throws {
        var tree = try FixtureTree(name: "history-pref")
        defer { tree.remove() }
        try tree.file("keep", bytes: 6_000)
        let index = try Scan.run(root: tree.root).get().inventory
        let (model, disk) = app(tree, index: index)
        defer { model.stop(); StoredState.forget(disk.identity) }
        model.settings.keepsIndexesForDisconnectedDisks = true
        await model.saveIndex(for: disk)
        let url = try #require(AppSupport.indexFile(for: disk.identity.rawValue))
        disk.volume = ModelFixtures.volume(disk.volume.name, at: nil)
        model.releaseForTesting(disk)
        #expect(disk.inventory != nil)
        #expect(FileManager.default.fileExists(atPath: url.path))
        model.settings.keepsIndexesForDisconnectedDisks = false
        model.applyDisconnectedStoragePreference()
        #expect(disk.inventory == nil)
        #expect(disk.childIndex == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(FileManager.default.fileExists(atPath: tree.root.appending(path: "keep").path))
    }
}
