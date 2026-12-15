//
//  DiskComparisonTests.swift
//  DiskBopKitTests
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore
@testable import DiskBopKit

@MainActor
@Suite("Comparing saved file lists", .serialized)
struct DiskComparisonTests {
    init() { ModelFixtures.useScratchHome() }

    private func scan(_ tree: FixtureTree, _ name: String) throws -> Disk {
        let disk = ModelFixtures.mountedDisk(at: tree.root, name: name)
        disk.inventory = try DirectoryScanner.scan(root: tree.root).get().inventory
        return disk
    }

    @Test("The three Compare buttons open just the chosen pair even with a third disk and local copies")
    func selectedPair() async throws {
        let stamp = Date(timeIntervalSince1970: 1_600_000_000)
        var one = try FixtureTree(name: "compare-left")
        var two = try FixtureTree(name: "compare-right")
        var three = try FixtureTree(name: "compare-extra")
        defer { one.remove(); two.remove(); three.remove() }
        for path in ["A/shared.jpg", "B/shared.jpg", "A/mine.jpg", "B/mine.jpg", "extra.jpg"] {
            try one.file(path, bytes: 42_000, modified: stamp)
        }
        for path in ["shared.jpg", "Copy/shared.jpg", "yours.jpg"] {
            try two.file(path, bytes: 42_000, modified: stamp)
        }
        try three.file("extra.jpg", bytes: 42_000, modified: stamp)
        let left = try scan(one, "Photos")
        let right = try scan(two, "Archive")
        let extra = try scan(three, "Spare")
        let app = AppModel(settings: .temporary())
        defer { app.stop() }
        app.settings.minimumVisibleBytes = 0
        app.adopt([left, right, extra])
        let mine = try #require(left.inventory)
        let theirs = try #require(right.inventory)
        let totals = Twins.compare(mine, named: "Photos", with: theirs, named: "Archive")
        #expect(totals.shared.items == 2 && totals.left.items == 3 && totals.right.items == 1)

        app.openComparison(left, against: right.identity, wanting: .onAnotherDisk)
        await app.queryTask?.value
        #expect(app.tab == .files && app.query.comparisonDisk == right.identity)
        #expect(app.results.nodes.map { mine.name(of: Int($0)) } == ["shared.jpg", "shared.jpg"])
        #expect(app.results.matchedAllocated == totals.shared.bytes)
        #expect(left.twins == nil && right.twins != nil && extra.twins == nil)
        _ = await app.prepareTwins(for: .onAnotherDisk, on: left.identity)
        #expect(left.twins == nil && extra.twins != nil)

        app.openComparison(left, against: right.identity, wanting: .nowhereElse)
        await app.queryTask?.value
        #expect(app.results.nodes.map { mine.name(of: Int($0)) }.sorted() == [
            "extra.jpg", "mine.jpg", "mine.jpg"
        ])
        #expect(app.results.matchedAllocated == totals.left.bytes)
        app.openComparison(right, against: left.identity, wanting: .nowhereElse)
        await app.queryTask?.value
        #expect(app.selectedDisk === right)
        #expect(app.results.nodes.map { theirs.name(of: Int($0)) } == ["yours.jpg"])
        #expect(app.results.matchedAllocated == totals.right.bytes)
    }

    @Test("Media on one disk needs no table and a missing or paused comparison never implies uniqueness")
    func missingOrPaused() async throws {
        var tree = try FixtureTree(name: "compare-solo")
        defer { tree.remove() }
        try tree.file("photo.jpg", bytes: 100_000)
        let disk = try scan(tree, "Local")
        let app = AppModel(settings: .temporary())
        defer { app.stop() }
        app.settings.minimumVisibleBytes = 0
        ModelFixtures.showing(disk, in: app)
        let empty = await app.prepareTwins(for: .onAnotherDisk, on: disk.identity)
        #expect(empty?.diskCount == 0 && disk.twins == nil)
        app.openComparison(disk, against: VolumeIdentity(uuid: "Missing"), wanting: .nowhereElse)
        await app.queryTask?.value
        #expect(app.queryIssue != nil && app.results.nodes.isEmpty)
        app.memoryPressureChanged(.warning)
        app.query.comparisonDisk = nil
        app.runQuery()
        await app.queryTask?.value
        #expect(disk.twins == nil && app.queryIssue != nil && app.results.nodes.isEmpty)
        app.memoryPressureChanged(.normal)
        app.runQuery()
        await app.queryTask?.value
        #expect(disk.twins != nil)
        #expect(app.queryIssue == nil)
        #expect(app.results.matchCount == 1)
        disk.inventory = nil
        #expect(disk.twins == nil)
    }

    @Test("An interrupted filter never installs a table after the selection has changed")
    func cancel() async throws {
        let app = AppModel(settings: .temporary())
        defer { app.stop() }
        let inventory = StartupTests.tree(entries: 120_000)
        let disk = ModelFixtures.mountedDisk(at: inventory.root)
        disk.inventory = inventory
        ModelFixtures.showing(disk, in: app)
        app.query.elsewhere = .onThisDisk
        app.runQuery()
        let old = try #require(app.queryTask)
        app.query.elsewhere = .any
        app.runQuery()
        await old.value
        await app.queryTask?.value
        #expect(old.isCancelled && disk.twins == nil && app.queryIssue == nil)
    }
}
