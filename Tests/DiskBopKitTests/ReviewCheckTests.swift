//
//  ReviewCheckTests.swift
//  DiskBopKitTests
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore
@testable import DiskBopKit

@MainActor
@Suite("Last review")
struct ReviewCheckTests {
    private func check(_ inventory: Inventory, with map: ChildIndex? = nil) -> ReviewCheck {
        ReviewCheck(
            inventory: inventory,
            children: map,
            identity: VolumeIdentity(uuid: "LastReview"),
            name: "Test",
            twins: nil
        )
    }

    private func node(_ url: URL, in index: Inventory) throws -> Int32 {
        try #require(ChildIndex(index).node(for: url.path(), in: index))
    }

    @Test("A hard link elsewhere, unless everything sharing the bytes was chosen")
    func hardLinks() async throws {
        var fixture = try FixtureTree(name: "sharing-review")
        defer { fixture.remove() }
        let first = try fixture.file("one", bytes: 42_000)
        try fixture.hardLink("copies/two", to: "one")
        let folder = fixture.root.appending(path: "copies")
        let index = try Scan.run(root: fixture.root).get().inventory
        let one = try node(first, in: index)
        let selection = ReviewSelection()
        selection.toggle(node: one, in: index)
        let single = await check(index).run(selection.chosen)
        #expect(single.changed.isEmpty)
        let key = index.path(of: Int(one))
        #expect(single.cautions[key]?.contains { $0.text.contains("Shares storage with two") } == true)
        selection.toggle(node: try node(folder, in: index), in: index)
        let together = await check(index).run(selection.chosen)
        #expect(together.changed.isEmpty)
        #expect(together.cautions[key]?.contains { $0.text.contains("Shares storage") } != true)
    }

    @Test("Another file at the chosen path fails review and survives a delayed move result")
    func replacement() async throws {
        ModelFixtures.useScratchHome()
        var fixture = try FixtureTree(name: "replacement-review")
        defer { fixture.remove() }
        let file = try fixture.file("old.log", bytes: 8_192)
        let before = try Scan.run(root: fixture.root).get().inventory
        let old = try node(file, in: before)
        let chosen = ReviewSelection.items(for: [old], in: before)
        try Data(count: 8_192).write(to: file, options: .atomic)
        let after = try Scan.run(root: fixture.root).get().inventory
        let result = await check(after, with: ChildIndex(before)).run(chosen)
        let item = try #require(chosen.first)
        #expect(result.changed == [item.path])
        let model = AppModel(settings: .temporary())
        model.settings.keepsHistory = false
        let disk = ModelFixtures.mountedDisk(at: fixture.root, name: "review-\(UUID())")
        disk.inventory = after
        disk.childIndex = ChildIndex(after)
        disk.isWatching = false
        ModelFixtures.showing(disk, in: model)
        defer { model.stop() }
        let pending = ScanToken()
        disk.scanToken = pending
        await model.absorb(TrashOutcome(moved: [item.path]), for: disk, matching: [item.path: item.fileID])
        let live = try #require(disk.inventory)
        let kept = try node(file, in: live)
        #expect(live.fileID[Int(kept)] != item.fileID)
        #expect(disk.scanToken === pending)
        pending.cancel()
    }

    @Test("Same selection count, new selection and warning order")
    func replaceSelection() async throws {
        var fixture = try FixtureTree(name: "selection-review")
        defer { fixture.remove() }
        let file = try fixture.file("one", bytes: 70)
        let two = try fixture.file("two", bytes: 42_000)
        let index = try Scan.run(root: fixture.root).get().inventory
        let selection = ReviewSelection()
        selection.toggle(node: try node(file, in: index), in: index)
        let before = selection.revision
        let first = try #require(selection.chosen.first)
        selection.remove(first)
        selection.toggle(node: try node(two, in: index), in: index)
        #expect(selection.revision != before)
        #expect(selection.chosen.count == 1 && selection.chosen.first?.name == "two")
        let result = await check(index).run(selection.chosen)
        #expect(result.changed.isEmpty)
    }
}
