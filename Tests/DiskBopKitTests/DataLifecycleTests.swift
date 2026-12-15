//
//  DataLifecycleTests.swift
//  DiskBopKitTests
//

import Foundation
import Testing
import DiskBopCore
import DiskBopFixtures
@testable import DiskBopKit

@MainActor
@Suite("Long operations and disk changes")
struct DataLifecycleTests {
    private func mounted(_ tree: FixtureTree) throws -> (AppModel, Disk) {
        ModelFixtures.useScratchHome()
        let model = AppModel(settings: .temporary())
        let name = "test-\(UUID())"
        let disk = ModelFixtures.mountedDisk(at: tree.root, name: name)
        disk.volume = ModelFixtures.volume(name, at: tree.root, encrypted: true)
        let index = try Scan.run(root: tree.root).get().inventory
        disk.inventory = index
        disk.childIndex = ChildIndex(index)
        disk.isWatching = false
        ModelFixtures.showing(disk, in: model)
        return (model, disk)
    }

    @Test("Locking the disk drops duplicate work and media state")
    func release() async throws {
        var tree = try FixtureTree(name: "read-release")
        defer { tree.remove() }
        try tree.file("one.jpg", bytes: 64_000)
        try tree.file("two.jpg", bytes: 64_000)
        let (model, disk) = try mounted(tree)
        defer { model.stop() }
        let index = try #require(disk.inventory)
        model.review.toggle(node: 1, in: index)
        disk.readToken = ScanToken()
        let duplicate = Task { await model.findDuplicates(on: disk) }
        let media = Task { await model.gatherMedia(for: disk) }
        await Task.yield()
        let stop = disk.duplicateStop
        let read = try #require(disk.readToken)
        model.releaseForTesting(disk)
        await duplicate.value
        await media.value
        #expect(read.isCancelled)
        #expect(stop?.isCancelled != false)
        #expect(disk.duplicateProgress == nil && disk.duplicateStop == nil)
        #expect(disk.duplicates == nil && disk.inventory == nil && disk.childIndex == nil)
        #expect(disk.readToken == nil && !disk.isGatheringMedia && disk.mediaGatherer == nil)
        #expect(model.review.isEmpty)
    }

    @Test("A cancelled scan cannot clear progress on the next one")
    func immediatelyRestart() async throws {
        var tree = try FixtureTree(name: "read-restart")
        defer { tree.remove() }
        for number in 0..<90 { try tree.file("\(number).zip", bytes: 10_000) }
        let (model, disk) = try mounted(tree)
        defer { model.stop() }
        let first = Task { await model.findDuplicates(on: disk) }
        let deadline = Date().addingTimeInterval(3)
        while disk.duplicateStop == nil && disk.duplicates == nil && Date() < deadline {
            await Task.yield()
        }
        let stop = disk.duplicateStop
        model.stopFindingDuplicates(on: disk)
        #expect(stop?.isCancelled != false)
        #expect(disk.duplicateProgress == nil && disk.duplicateStop == nil)
        await model.findDuplicates(on: disk)
        await first.value
        let report = try #require(disk.duplicates)
        #expect(report.filesRead == 90 && !report.wasStopped)
        #expect(disk.duplicateProgress == nil && disk.duplicateStop == nil)
    }

    @Test("Manual, watch and agent work have distinct priorities")
    func priorities() throws {
        let tree = try FixtureTree(name: "read-priority")
        defer { tree.remove() }
        let (model, disk) = try mounted(tree)
        defer { model.stop() }
        let direct = model.scanOptions(for: disk)
        let watch = model.scanOptions(for: disk, passive: true)
        var agent = watch
        agent.isBackgroundAgent = true
        #expect(direct.quality == .userInitiated)
        #expect(watch.quality == .utility)
        #expect(agent.quality == .background)
        #expect(watch.workerCount <= 2 && watch.workerCount <= direct.workerCount)
    }
}
