//
//  WatchLifecycleTests.swift
//  DiskBopKitTests
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore
@testable import DiskBopKit

@MainActor
@Suite("Watching and changing scope", .serialized)
struct WatchLifecycleTests {
    init() { ModelFixtures.useScratchHome() }

    private func local(_ name: String) -> Disk {
        Disk(volume: DiscoveredVolume(
            identity: VolumeIdentity(uuid: name),
            url: URL(filePath: "/"),
            name: name,
            connection: .internalDisk,
            mediaKind: .solidState,
            format: "APFS",
            isReadOnly: true,
            isEncrypted: false,
            isRoot: true
        ))
    }

    private func model(showing disk: Disk) -> AppModel {
        let model = AppModel(settings: .temporary())
        model.settings.keepsHistory = false
        ModelFixtures.showing(disk, in: model)
        return model
    }

    @Test("Memory pressure defers passive scans and resumes interrupted work without changing preferences")
    func pressurePausesOnlyWork() async throws {
        let fixture = try FixtureTree(name: "pressure")
        defer { fixture.remove() }
        let disk = ModelFixtures.mountedDisk(at: fixture.root, name: "Pressure")
        let model = model(showing: disk)
        defer { model.stop() }
        let token = ScanToken()
        disk.scanToken = token
        disk.phase = .catchingUp
        disk.isPassiveScan = true
        disk.pendingBatch = [fixture.root.path]
        model.memoryPressureChanged(.warning)
        #expect(token.isCancelled)
        #expect(disk.isWatching && !disk.arePausedFileUpdates)
        #expect(disk.wantsReconciliation && disk.waitingForMemory)
        #expect(model.pendingChanges[disk.identity]?.contains(fixture.root.path) == true)
        let changes = FileChanges(directories: [fixture.root.path], needsFullReconciliation: false)
        model.absorb(changes, for: disk.identity)
        #expect(model.refreshTasks.isEmpty)
        model.memoryPressureChanged(.normal)
        #expect(!disk.waitingForMemory)
        #expect(model.refreshTasks[disk.identity] != nil)
        model.memoryPressureChanged(.critical)
        model.setFileUpdatesPaused(true, for: disk)
        model.memoryPressureChanged(.normal)
        #expect(model.refreshTasks.isEmpty)
        #expect(disk.arePausedFileUpdates)
    }

    @Test("A critical warning interrupts a manual scan but keeps the last usable index")
    func pressureRetainsResults() throws {
        let fixture = try FixtureTree(name: "pressure-user")
        defer { fixture.remove() }
        let disk = ModelFixtures.mountedDisk(at: fixture.root)
        let model = model(showing: disk)
        defer { model.stop() }
        let previous = try DirectoryScanner.scan(root: fixture.root).get().inventory
        disk.inventory = previous
        let token = ScanToken()
        disk.scanToken = token
        disk.phase = .reading(entries: 34, directory: "Work")
        model.memoryPressureChanged(.warning)
        #expect(!token.isCancelled)
        model.memoryPressureChanged(.critical)
        #expect(token.isCancelled)
        #expect(disk.scanToken == nil)
        #expect(disk.failure?.contains("memory") == true)
        #expect(disk.inventory?.revision == previous.revision)
        model.memoryPressureChanged(.normal)
        #expect(model.refreshTasks.isEmpty)
    }

    @Test("A long pause bounds queued paths and catches all changes on resume")
    func boundedBacklog() async throws {
        var fixture = try FixtureTree(name: "pressure-burst")
        defer { fixture.remove() }
        let disk = ModelFixtures.mountedDisk(at: fixture.root)
        let model = model(showing: disk)
        defer { model.stop() }
        disk.inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        model.memoryPressureChanged(.warning)
        let limit = IndexUpkeep.pendingLimit
        let paths = (0..<limit).map { fixture.root.appending(path: "d\($0)").path }
        let changes = FileChanges(directories: paths, needsFullReconciliation: false)
        model.absorb(changes, for: disk.identity)
        model.absorb(changes, for: disk.identity)
        #expect(!disk.wantsReconciliation)
        #expect(model.pendingChanges[disk.identity]?.count == limit)
        try fixture.file("new/arrived", bytes: 42)
        let next = FileChanges(directories: [fixture.root.path], needsFullReconciliation: false)
        model.absorb(next, for: disk.identity)
        model.absorb(changes, for: disk.identity)
        #expect(model.pendingChanges[disk.identity] == nil)
        #expect(disk.wantsReconciliation && model.refreshTasks.isEmpty)
        model.memoryPressureChanged(.normal)
        await model.applyPendingChanges(for: disk.identity)
        #expect(disk.inventory?.count == 3)
        #expect(!disk.wantsReconciliation)
    }

    @Test("Capacity without a grant has no scan, file watcher or pending file work")
    func capacityOnly() async throws {
        let disk = local("space-\(UUID())")
        let app = model(showing: disk)
        defer { app.stop() }
        app.setWatching(true, for: disk)
        #expect(disk.state == .capacityOnly)
        #expect(app.capacityTimer?.isValid == true)
        let deadline = Date().addingTimeInterval(3)
        while disk.capacity == nil, Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(disk.capacity != nil)
        #expect(disk.inventory == nil)
        #expect(disk.watcher == nil)
        #expect(disk.scanToken == nil)
        #expect(!app.hasScheduledWorkForTesting(disk))
        app.setWatching(false, for: disk)
        #expect(app.capacityTimer == nil)
        #expect(disk.state == .needsAccess)
    }

    @Test("External space-only watching never starts a repeating timer")
    func external() {
        let disk = Disk(volume: ModelFixtures.volume("external-\(UUID())", at: nil))
        let app = model(showing: disk)
        defer { app.stop() }
        app.setWatching(true, for: disk)
        #expect(app.capacityTimer == nil)
        #expect(disk.watcher == nil)
    }

    @Test("Choosing a new folder clears previous results and a one-off scan stays one-off")
    func chooseScope() async throws {
        var fixture = try FixtureTree(name: "switch-scopes")
        defer { fixture.remove() }
        let old = try fixture.directory("old")
        let new = try fixture.directory("new")
        try fixture.file("old/keep.txt", bytes: 800_000)
        try fixture.file("new/different.bin", bytes: 700_000)
        let disk = local("grant-\(UUID())")
        let app = model(showing: disk)
        defer { app.stop() }
        #expect(app.authorize(old, for: disk))
        await app.scan(disk)
        let index = try #require(disk.inventory)
        #expect(disk.watcher == nil)
        #expect(disk.allowsFileChanges)
        let data = try #require(disk.bookmark)
        let url = try #require(FolderAccess.resolve(data)?.url)
        #expect(url.standardizedFileURL.path == old.standardizedFileURL.path)
        app.review.toggle(node: 1, in: index)
        app.requestTrash([1])
        #expect(!app.review.isEmpty)
        #expect(app.authorize(new, for: disk))
        #expect(disk.inventory == nil)
        #expect(disk.childIndex == nil)
        #expect(app.pendingTrash.isEmpty)
        #expect(app.review.isEmpty)
        #expect(app.results.nodes.isEmpty)
        await app.scan(disk)
        let fresh = try #require(disk.inventory)
        #expect(fresh.name(of: 1) == "different.bin")
        #expect(disk.watcher == nil)
        #expect(!disk.isWatching)
        let wrong = Disk(volume: ModelFixtures.volume("other", at: URL(filePath: "/Volumes/Other")))
        app.adopt([disk, wrong])
        #expect(!app.authorize(new, for: wrong))
        #expect(wrong.accessURL == nil)
    }

    @Test("Pausing survives a relaunch and blocks the helper. Disabled Watch stays off after a rescan.")
    func pauseAndResume() async throws {
        var fixture = try FixtureTree(name: "pause")
        defer { fixture.remove() }
        try fixture.file("before", bytes: 4_096)
        let disk = ModelFixtures.mountedDisk(at: fixture.root, name: "pause-\(UUID())")
        let app = model(showing: disk)
        defer { app.stop() }
        disk.bookmark = Data([1, 2, 3])
        await app.scan(disk)
        #expect(disk.watcher != nil)
        app.setFileUpdatesPaused(true, for: disk)
        #expect(disk.watcher == nil)
        let record = DiskRecord(disk)
        #expect(!record.isKeptCurrentInBackground)
        let restored = try JSONDecoder().decode(DiskRecord.self, from: JSONEncoder().encode(record))
        #expect(restored.rememberedDisk().arePausedFileUpdates)
        try fixture.file("during-pause", bytes: 4_096)
        app.setFileUpdatesPaused(false, for: disk)
        await app.applyPendingChanges(for: disk.identity)
        #expect(disk.inventory?.count == 3)
        #expect(DiskRecord(disk).isKeptCurrentInBackground)
        app.setWatching(false, for: disk)
        await app.scan(disk)
        #expect(disk.watcher == nil)
        #expect(!app.hasScheduledWorkForTesting(disk))
    }

    @Test("A repeated folder change queues separately and reconciliation never steals a foreground scan")
    func changeDuringRead() async throws {
        var fixture = try FixtureTree(name: "dirty")
        defer { fixture.remove() }
        try fixture.file("burst/one", bytes: 4_096)
        let disk = ModelFixtures.mountedDisk(at: fixture.root, name: "busy-\(UUID())")
        let app = model(showing: disk)
        defer { app.stop() }
        let path = fixture.root.appending(path: "burst").path
        let token = ScanToken()
        disk.scanToken = token
        disk.phase = .reading(entries: 1, directory: "burst")
        let event = FileChanges(directories: [path], needsFullReconciliation: false)
        app.absorb(event, for: disk.identity)
        #expect(app.pendingChanges[disk.identity]?.contains(path) == true)
        app.absorb(FileChanges(directories: [], needsFullReconciliation: true), for: disk.identity)
        await app.applyPendingChanges(for: disk.identity)
        #expect(disk.wantsReconciliation)
        #expect(disk.scanToken === token)
        #expect(!token.isCancelled)
        await app.scan(disk)
        #expect(token.isCancelled)
        #expect(!disk.wantsReconciliation)
        disk.pendingBatch = [path]
        disk.scanToken = ScanToken()
        try fixture.file("burst/two", bytes: 4_096)
        app.absorb(event, for: disk.identity)
        await app.applyPendingChanges(for: disk.identity)
        #expect(app.pendingChanges[disk.identity]?.contains(path) == true)
        disk.scanToken = nil
        disk.pendingBatch = []
        await app.applyPendingChanges(for: disk.identity)
        #expect(disk.inventory?.count == 4)
    }

    @Test("Refreshing a second, smaller disk leaves the open folder and review untouched")
    func otherDisk() async throws {
        var fixture = try FixtureTree(name: "other")
        defer { fixture.remove() }
        try fixture.file("new", bytes: 512)
        let first = local("first-\(UUID())")
        first.inventory = SampleDisks.inventory()
        let other = ModelFixtures.mountedDisk(at: fixture.root, name: "other-\(UUID())")
        let app = model(showing: first)
        defer { app.stop() }
        app.adopt([first, other])
        let index = try #require(first.inventory)
        let folder = try #require((3..<index.count).first { index.isDirectory($0) })
        app.open(folder: Int32(folder))
        app.review.toggle(node: 1, in: index)
        await app.scan(other)
        try fixture.file("another", bytes: 1024)
        app.pendingChanges[other.identity] = [fixture.root.path]
        await app.applyPendingChanges(for: other.identity)
        #expect(other.inventory?.count == 3)
        #expect(app.query.scope == Int32(folder))
        #expect(app.review.count == 1)
    }

    @Test("A locked volume drops file names, pending actions and the in-memory tool report")
    func lock() async throws {
        let model = SampleDisks.toolsModel()
        let disk = try #require(model.selectedDisk)
        let index = try #require(disk.inventory)
        disk.tools = (model.userHome, ToolStorage.report(
            in: index, children: ChildIndex(index), home: model.userHome
        ))
        disk.allowances = [index.rootPath: 2_000]
        model.review.toggle(node: 1, in: index)
        model.requestTrash([1])
        let locked = ModelFixtures.volume(disk.volume.name, at: nil, encrypted: true)
        await model.applyVolumes([locked], readCapacity: false)
        defer { model.stop() }
        #expect(disk.state == .locked)
        #expect(disk.inventory == nil)
        #expect(disk.childIndex == nil)
        #expect(disk.tools == nil)
        #expect(disk.capacity == nil)
        #expect(model.review.isEmpty)
        #expect(model.pendingTrash.isEmpty)
        #expect(model.results.nodes.isEmpty)
        #expect(DiskRecord(disk).allowances == nil)
        #expect(DiskRecord(disk).rememberedDisk().state == .disconnected)
    }

    @Test("A disconnected disk drops its file index when storage is disabled")
    func disconnected() async throws {
        var fixture = try FixtureTree(name: "no-drawer")
        defer { fixture.remove() }
        try fixture.file("one", bytes: 512)
        let disk = ModelFixtures.mountedDisk(at: fixture.root, name: "drawer-\(UUID())")
        let app = model(showing: disk)
        defer { app.stop() }
        app.settings.keepsIndexesForDisconnectedDisks = false
        await app.scan(disk)
        let index = try #require(AppSupport.indexFile(for: disk.identity.rawValue))
        #expect(FileManager.default.fileExists(atPath: index.path))
        disk.volume = ModelFixtures.volume(disk.volume.name, at: nil)
        app.releaseForTesting(disk)
        #expect(disk.inventory == nil)
        #expect(!FileManager.default.fileExists(atPath: index.path))
        await app.restoreIndexes()
        #expect(disk.inventory == nil)
    }
}

extension WatchLifecycleTests {
    @Test("An escalation waits, but a manual scan immediately supersedes the queued retry")
    func manualScanOvertakesRetry() async throws {
        var fixture = try FixtureTree(name: "retry-manual")
        defer { fixture.remove() }
        let disk = ModelFixtures.mountedDisk(at: fixture.root)
        let model = model(showing: disk)
        defer { model.stop() }
        let previous = try DirectoryScanner.scan(root: fixture.root).get().inventory
        disk.inventory = previous
        let now = ContinuousClock.now
        disk.refreshPacing.finishedScan(entries: 5_000_000, started: now, now: now)
        try fixture.file("new/arrived", bytes: 42)
        let ordinary = FileChanges(directories: [fixture.root.path], needsFullReconciliation: false)
        model.absorb(ordinary, for: disk.identity)
        let dropped = FileChanges(directories: [], needsFullReconciliation: true)
        for _ in 0..<20 { model.absorb(dropped, for: disk.identity) }
        await model.applyPendingChanges(for: disk.identity)
        #expect(disk.inventory?.revision == previous.revision)
        #expect(disk.wantsReconciliation && model.refreshTasks.count == 1)
        #expect(model.pendingChanges[disk.identity] == nil)
        let retry = try #require(model.refreshTasks[disk.identity])
        await model.scan(disk)
        #expect(disk.inventory?.count == 3)
        #expect(retry.isCancelled)
        #expect(!disk.wantsReconciliation)
        // The live watcher can legitimately report the new file during I/O.
        // Any such folder updates must not be stuck behind the old retry.
        model.absorb(ordinary, for: disk.identity)
        #expect(model.pendingChanges[disk.identity]?.contains(fixture.root.path) == true)
        #expect(model.refreshTasks[disk.identity]?.isCancelled == false)
    }

    @Test("Pausing and ejecting a watched disk both cancel its delayed scan")
    func cancelDelayedScan() throws {
        let fixture = try FixtureTree(name: "retry-cancel")
        defer { fixture.remove() }
        let disk = ModelFixtures.mountedDisk(at: fixture.root)
        let model = model(showing: disk)
        defer { model.stop() }
        disk.inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let now = ContinuousClock.now
        disk.refreshPacing.finishedScan(entries: 5_000_000, started: now, now: now)
        model.queueReconciliation(for: disk)
        #expect(disk.wantsReconciliation && model.refreshTasks.count == 1)
        model.setFileUpdatesPaused(true, for: disk)
        #expect(disk.refreshPacing.remaining(fullScan: true) == .zero)
        #expect(!disk.wantsReconciliation && model.refreshTasks.isEmpty)
        model.setFileUpdatesPaused(false, for: disk)
        #expect(disk.wantsReconciliation && model.refreshTasks.count == 1)
        model.releaseForTesting(disk)
        #expect(!disk.wantsReconciliation && model.refreshTasks.isEmpty)
    }
}
