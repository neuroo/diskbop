//
//  SpaceTrailTests.swift
//  DiskBopCoreTests
//
//  The two passes the space browser is built on: where the weight goes, and
//  what the big things down there are.
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore

@Suite("Following the weight")
struct SpaceTrailTests {

    /// A tree with one obvious answer at the bottom of a corridor of folders
    /// that each hold almost nothing of their own.
    private struct Corridor {
        var fixture: FixtureTree
        let inventory: Inventory
        let children: ChildIndex
    }

    private func corridor() throws -> Corridor {
        var fixture = try FixtureTree(name: "space-corridor")
        try fixture.file("Library/Developer/Xcode/DerivedData/big.a", bytes: 900_000)
        try fixture.file("Library/Developer/Xcode/small.txt", bytes: 1_000)
        try fixture.file("Library/Caches/cache.bin", bytes: 20_000)
        try fixture.file("Movies/clip.mov", bytes: 40_000)
        let inventory = try Scan.run(root: fixture.root).get().inventory
        return Corridor(fixture: fixture, inventory: inventory, children: ChildIndex(inventory))
    }

    private func node(_ path: String, in inventory: Inventory, _ children: ChildIndex) throws -> Int32 {
        let full = inventory.root.appending(path: path, directoryHint: .notDirectory)
            .path(percentEncoded: false)
        return try #require(children.node(for: full, in: inventory))
    }

    @Test("the biggest things below a folder, wherever they are")
    func heaviestReachesTheWholeSubtree() throws {
        let corridor = try corridor()
        defer { corridor.fixture.remove() }
        let inventory = corridor.inventory
        let children = corridor.children

        let library = try node("Library", in: inventory, children)
        let weight = SpaceTrail.heaviest(under: library, in: inventory, children: children)
        let names = weight.items.map { inventory.name(of: Int($0.node)) }

        // Four levels down, and listed first: the point of the pass is that
        // nobody has to go and find it.
        #expect(names.first == "big.a")
        #expect(names.contains("cache.bin"))
        // Movies is not below Library.
        #expect(!names.contains("clip.mov"))
        #expect(weight.count == 3)
    }

    /// The line the screen prints from this is what decides how somebody
    /// spends the next ten minutes: a handful of files, or thousands of small
    /// ones and no point picking through them.
    @Test("what share the listed files come to")
    func shareOfTheWhole() throws {
        let corridor = try corridor()
        defer { corridor.fixture.remove() }
        let inventory = corridor.inventory
        let children = corridor.children

        let weight = SpaceTrail.heaviest(under: 0, in: inventory, children: children, limit: 1)
        #expect(weight.items.count == 1)
        #expect(weight.listedShare > 0.9, "one file is nearly all of this tree")
        #expect(weight.count == 4, "every file below is counted, not just the listed one")
    }

    /// Trimming the pile raises the bar it collects against, which is the only
    /// reason this can be asked of a whole disk on a click. It must not change
    /// the answer.
    @Test("trimming as it goes gives the same answer as keeping everything")
    func trimmingDoesNotChangeTheAnswer() throws {
        var fixture = try FixtureTree(name: "space-trim")
        defer { fixture.remove() }
        for index in 0..<600 {
            try fixture.file("bulk/file-\(index).bin", bytes: 1_000 + index * 37)
        }
        let inventory = try Scan.run(root: fixture.root).get().inventory
        let children = ChildIndex(inventory)

        let trimmed = SpaceTrail.heaviest(under: 0, in: inventory, children: children, limit: 10)
        // The same question asked of a pile that is never trimmed, because the
        // limit is larger than the tree.
        let whole = SpaceTrail.heaviest(under: 0, in: inventory, children: children, limit: 10_000)

        #expect(trimmed.items.map(\.node) == Array(whole.items.prefix(10).map(\.node)))
        #expect(trimmed.total == whole.total)
        #expect(trimmed.count == whole.count)
    }

    @Test("a package is one item and is never opened up")
    func packagesAreLeaves() throws {
        var fixture = try FixtureTree(name: "space-package")
        defer { fixture.remove() }
        try fixture.file("Apps/Thing.app/Contents/MacOS/thing", bytes: 700_000)
        let inventory = try Scan.run(root: fixture.root).get().inventory
        let children = ChildIndex(inventory)

        let weight = SpaceTrail.heaviest(under: 0, in: inventory, children: children)
        let names = weight.items.map { inventory.name(of: Int($0.node)) }
        #expect(names == ["Thing.app"])
        #expect(!names.contains("thing"), "the inside of an app is not somebody's decision")
    }

    @Test("an unreadable folder below makes every figure a floor")
    func unreadableSubtreeIsSaidSo() throws {
        let corridor = try corridor()
        defer { corridor.fixture.remove() }
        var inventory = corridor.inventory
        let children = corridor.children

        let locked = try node("Library/Caches", in: inventory, children)
        inventory.markUnreadable(Int(locked), errorCode: EACCES)
        let weight = SpaceTrail.heaviest(under: 0, in: inventory, children: children)
        #expect(weight.isPartial)
    }
}
