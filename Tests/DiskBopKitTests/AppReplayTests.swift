//
//  AppReplayTests.swift
//  DiskBopKitTests
//

import Foundation
import Testing
import DiskBopFixtures
import DiskBopCore
@testable import DiskBopKit

@MainActor
@Suite("Recover watched changes on reopening", .serialized)
struct AppReplayTests {
    private func local(_ tree: FixtureTree, index: Inventory) -> (AppModel, Disk) {
        ModelFixtures.useScratchHome()
        let disk = Disk(volume: DiscoveredVolume(
            identity: VolumeIdentity(uuid: UUID().uuidString),
            url: URL(filePath: "/"),
            name: "Test",
            connection: .internalDisk,
            mediaKind: .solidState,
            format: "APFS",
            isReadOnly: true,
            isEncrypted: false,
            isRoot: true
        ))
        disk.accessURL = tree.root
        disk.isWatching = true
        disk.inventory = index
        disk.childIndex = ChildIndex(index)
        let model = AppModel(settings: .temporary())
        model.settings.keepsHistory = false
        ModelFixtures.showing(disk, in: model)
        model.startWatching(disk)
        return (model, disk)
    }

    private func wait(for description: String, _ predicate: () -> Bool) async throws {
        let until = Date().addingTimeInterval(12)
        while !predicate() && Date() < until {
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(predicate(), "Timed out waiting for \(description)")
    }

    @Test("A quiet disk commits the most recent batch once the write limit expires")
    func lastBatchReachesDisk() async throws {
        var tree = try FixtureTree(name: "app-last-write")
        defer { tree.remove() }
        let previous = try Scan.forWatching(root: tree.root).get().inventory
        let (model, disk) = local(tree, index: previous)
        defer { model.stop() }
        await model.saveIndex(for: disk, force: true)
        let url = try #require(AppSupport.indexFile(for: disk.identity.rawValue))
        #expect(disk.lastSavedRevision == previous.revision)
        disk.indexSavedAt = Date().addingTimeInterval(0.9 - IndexUpkeep.indexSaveInterval)
        try tree.file("first", bytes: 42)
        disk.inventory = try Scan.forWatching(root: tree.root).get().inventory
        await model.saveIndex(for: disk)
        let pending = try #require(disk.indexSaveTask)
        try tree.file("last", bytes: 84)
        let latest = try Scan.forWatching(root: tree.root).get().inventory
        disk.inventory = latest
        await model.saveIndex(for: disk)
        #expect(disk.lastSavedRevision == previous.revision)
        #expect(disk.indexSaveTask == pending)
        try await wait(for: "last batch to be saved") { disk.lastSavedRevision == latest.revision }
        #expect(disk.indexSaveTask == nil)
        #expect(try InventorySnapshot.read(from: url).count == 3)
    }

    @Test("A paused disk cancels a queued index write")
    func delayedSaveCancellation() async throws {
        let tree = try FixtureTree(name: "app-cancel-save")
        defer { tree.remove() }
        let previous = try Scan.forWatching(root: tree.root).get().inventory
        let (model, disk) = local(tree, index: previous)
        defer { model.stop() }
        disk.indexSavedAt = Date()
        await model.saveIndex(for: disk)
        let pending = try #require(disk.indexSaveTask)
        model.setFileUpdatesPaused(true, for: disk)
        #expect(pending.isCancelled && disk.indexSaveTask == nil)
        #expect(disk.lastSavedRevision == nil)
    }

    @Test("A timer that expires during a refresh writes only the final index")
    func saveWaitsForRefresh() async throws {
        var tree = try FixtureTree(name: "app-save-busy")
        defer { tree.remove() }
        let before = try Scan.forWatching(root: tree.root).get().inventory
        let (model, disk) = local(tree, index: before)
        defer { model.stop() }
        disk.indexSavedAt = Date().addingTimeInterval(0.5 - IndexUpkeep.indexSaveInterval)
        await model.saveIndex(for: disk)
        let delayed = try #require(disk.indexSaveTask)
        disk.scanToken = ScanToken()
        await delayed.value
        let url = try #require(AppSupport.indexFile(for: disk.identity.rawValue))
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(disk.indexSaveDeferred && disk.indexSaveTask == nil)
        disk.scanToken = nil
        try tree.file("arrived", bytes: 42)
        model.pendingChanges[disk.identity] = [before.rootPath]
        await model.applyPendingChanges(for: disk.identity)
        try await wait(for: "an up-to-date index") { disk.lastSavedRevision == disk.inventory?.revision }
        #expect(!disk.indexSaveDeferred && disk.indexSaveTask == nil)
        #expect(try InventorySnapshot.read(from: url).count == 2)
    }

    @Test("A quiet batch survives a memory warning unless the disk is paused", arguments: [false, true])
    func delayedSaveAfterPressure(pause: Bool) async throws {
        let tree = try FixtureTree(name: "app-save-warning")
        defer { tree.remove() }
        let index = try Scan.forWatching(root: tree.root).get().inventory
        let (model, disk) = local(tree, index: index)
        defer { model.stop() }
        disk.indexSavedAt = Date().addingTimeInterval(0.5 - IndexUpkeep.indexSaveInterval)
        await model.saveIndex(for: disk)
        let delayed = try #require(disk.indexSaveTask)
        model.memoryPressureChanged(.warning)
        await delayed.value
        #expect(disk.indexSaveDeferred && disk.lastSavedRevision == nil)
        if pause { model.setFileUpdatesPaused(true, for: disk) }
        model.memoryPressureChanged(.normal)
        if !pause { try await wait(for: "a quiet save") { disk.lastSavedRevision == index.revision } }
        #expect(disk.indexSaveTask == nil && !disk.indexSaveDeferred)
        let url = try #require(AppSupport.indexFile(for: disk.identity.rawValue))
        #expect(FileManager.default.fileExists(atPath: url.path) == !pause)
    }

    @Test("Clocked out and live changes arrive without a full scan")
    func resume() async throws {
        var tree = try FixtureTree(name: "app-reopen")
        defer { tree.remove() }
        try tree.file("work/old", bytes: 42)
        let previous = try Scan.forWatching(root: tree.root).get().inventory
        try tree.file("work/while-closed", bytes: 512)
        try await Task.sleep(for: .milliseconds(450))
        let (model, disk) = local(tree, index: previous)
        defer { model.stop() }
        try #require(disk.watcher != nil)
        model.catchUpWhileAway(disk)
        try await wait(for: "offline file to appear") { disk.inventory?.count == 4 }
        #expect(disk.inventory?.generation == previous.generation)
        #expect(disk.scanSummary == nil)
        for number in 0..<90 {
            try tree.file("work/cache/\(number).bin", bytes: 512)
        }
        try await wait(for: "live burst to appear") { disk.inventory?.count == 95 }
        let current = try #require(disk.inventory)
        let fresh = try Scan.run(root: tree.root).get().inventory
        #expect(current.logicalSize[0] == fresh.logicalSize[0])
        #expect(current.allocatedSize[0] == fresh.allocatedSize[0])
        #expect(current.generation == previous.generation)
        #expect(disk.childIndex?.accounts(for: current) == true)
        model.setWatching(false, for: disk)
        #expect(disk.watcher == nil && disk.replay == nil)
        #expect(model.pendingChanges[disk.identity] == nil)
    }

    @Test("An index without a checkpoint is reconciled, paused work cannot restart")
    func legacy() async throws {
        var tree = try FixtureTree(name: "app-legacy")
        defer { tree.remove() }
        try tree.file("work/old", bytes: 42)
        let previous = try Scan.run(root: tree.root).get().inventory
        try tree.file("work/while-closed", bytes: 512)
        let (model, disk) = local(tree, index: previous)
        defer { model.stop() }
        model.catchUpWhileAway(disk)
        await disk.replay?.value
        #expect(disk.wantsReconciliation)
        await model.applyPendingChanges(for: disk.identity)
        #expect(disk.inventory?.count == 4)
        #expect(disk.inventory?.generation != previous.generation)
        model.catchUpWhileAway(disk)
        let pending = disk.replay
        model.setFileUpdatesPaused(true, for: disk)
        await pending?.value
        #expect(disk.watcher == nil && disk.replay == nil)
        #expect(!model.hasScheduledWorkForTesting(disk))
    }
}
