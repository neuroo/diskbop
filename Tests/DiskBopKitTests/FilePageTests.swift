//
//  FilePageTests.swift
//  DiskBopKitTests
//

import Foundation
import Testing
@testable import DiskBopCore
@testable import DiskBopKit

@MainActor
@Suite("Interactive query changes")
struct FilePageTests {
    @Test("Typing, changing folder and switching disks supersede an expensive search immediately")
    func preempt() async throws {
        let app = AppModel(settings: .temporary())
        defer { app.stop() }
        let index = StartupTests.tree(entries: 140_000)
        let disk = ModelFixtures.mountedDisk(at: index.root)
        disk.inventory = index
        let map = ChildIndex(index)
        disk.childIndex = map
        ModelFixtures.showing(disk, in: app)
        let folder = try #require(map.children(of: 0).first)
        app.focusedNode = folder
        app.query.searchText = "é"
        app.runQuery()
        #expect(app.isQuerying)
        #expect(app.results.nodes.isEmpty)
        #expect(app.focusedNode == nil)
        let old = try #require(app.queryTask)
        app.query.searchText = "file-1"
        app.runQuery()
        #expect(old.isCancelled)
        await app.queryTask?.value
        #expect(!app.isQuerying)
        #expect(!app.results.nodes.isEmpty)
        #expect(app.results.nodes.allSatisfy { index.name(of: Int($0)).contains("file-1") })
        #expect(app.results.hasMore)
        let first = app.results.nodes
        app.nextFilePage()
        await app.queryTask?.value
        #expect(app.queryPage == 1)
        #expect(!app.results.nodes.isEmpty)
        #expect(Set(first).isDisjoint(with: app.results.nodes))
        app.previousFilePage()
        await app.queryTask?.value
        #expect(app.results.nodes == first)
        app.open(folder: folder)
        #expect(!app.isQuerying)
        #expect(app.trail == [0, folder])
        app.goUp()
        let pending = try #require(app.queryTask)
        app.select(.disks)
        await pending.value
        #expect(pending.isCancelled)
        #expect(app.results.nodes.isEmpty)
        #expect(!app.isQuerying)
    }

    @Test("Large folders use bounded pages and keep choices between pages")
    func browse() throws {
        let app = AppModel(settings: .temporary())
        defer { app.stop() }
        let items: [SampleDisks.Item] = (1...2_340).map { .file("item-\($0)", 9_000_000, daysAgo: 3) }
        let index = SampleDisks.inventory(named: "sample", items: items, root: URL(filePath: "/sample"))
        let disk = ModelFixtures.mountedDisk(at: index.root)
        disk.inventory = index
        ModelFixtures.showing(disk, in: app)
        let first = app.results.nodes
        #expect(first.count == 1_000)
        let chosen = try #require(first.first)
        app.review.toggle(node: chosen, in: index)
        app.nextFilePage()
        app.nextFilePage()
        #expect(app.results.nodes.count == 340)
        #expect(!app.results.hasMore)
        #expect(app.queryPage == 2)
        app.query.minimumBytes = 1
        app.runQuery()
        #expect(app.queryPage == 0)
        #expect(app.results.nodes == Array(first.prefix(500)))
        #expect(app.review.contains(node: chosen, in: index))
    }
}
