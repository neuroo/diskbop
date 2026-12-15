//
//  StaleMapTests.swift
//  DiskBopCoreTests
//
//  A parent-to-children map belongs to one state of one index. Reading one
//  against a different index is not a wrong answer — it is a read off the end
//  of a column, and it took the app down while a scan was running.
//

import Testing
import DiskBopFixtures
@testable import DiskBopCore

@Suite("A map from another index")
struct StaleMapTests {

    private func tree(_ name: String, files: Int) throws -> (FixtureTree, Inventory) {
        var fixture = try FixtureTree(name: name)
        for index in 0..<files {
            try fixture.file("folder/file-\(index).bin", bytes: 4_096)
        }
        return (fixture, try Scan.run(root: fixture.root).get().inventory)
    }

    @Test("a map is refused by the index it does not account for")
    func accountsRefusesAnotherIndex() throws {
        let (big, bigInventory) = try tree("stale-big", files: 40)
        defer { big.remove() }
        let (small, smallInventory) = try tree("stale-small", files: 3)
        defer { small.remove() }

        let map = ChildIndex(bigInventory)
        #expect(map.accounts(for: bigInventory))
        #expect(!map.accounts(for: smallInventory), "different index, different node numbers")

        // And the same tree scanned again: a fresh index with a fresh
        // generation, which is the case a node count cannot tell apart.
        let rescanned = try Scan.run(root: bigInventory.root).get().inventory
        #expect(rescanned.count == bigInventory.count)
        #expect(!map.accounts(for: rescanned))
    }

    /// The crash, in one call. A map built from a forty-file tree hands out
    /// node numbers a three-file index has no columns for.
    @Test("browsing with a map from a larger index does not read past the columns")
    func browseSurvivesAStaleMap() throws {
        let (big, bigInventory) = try tree("stale-browse-big", files: 40)
        defer { big.remove() }
        let (small, smallInventory) = try tree("stale-browse-small", files: 3)
        defer { small.remove() }

        var query = FileQuery()
        query.minimumVisibleBytes = 0
        let results = InventoryQuery.browse(
            0,
            in: smallInventory,
            children: ChildIndex(bigInventory),
            query: query
        )
        // Whatever it answers, it answers without leaving the index it was
        // given. Nothing here can be checked about the list itself — the map
        // is nonsense — only that asking did not go off the end.
        #expect(results.nodes.allSatisfy { Int($0) < smallInventory.count })
    }

    @Test("and neither does the walk down for the biggest things below")
    func heaviestSurvivesAStaleMap() throws {
        let (big, bigInventory) = try tree("stale-heavy-big", files: 40)
        defer { big.remove() }
        let (small, smallInventory) = try tree("stale-heavy-small", files: 3)
        defer { small.remove() }

        let map = ChildIndex(bigInventory)
        let weight = SpaceTrail.heaviest(under: 0, in: smallInventory, children: map)
        #expect(weight.items.allSatisfy { Int($0.node) < smallInventory.count })
    }
}
