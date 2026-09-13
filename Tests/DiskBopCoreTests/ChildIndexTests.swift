//
//  ChildIndexTests.swift
//  DiskBopCoreTests
//
//  The parent-to-children map, which a refresh patches as it appends rather
//  than rebuilding from the columns every time. The whole of its safety is one
//  claim: a patched map must be indistinguishable from a freshly built one.
//  `RefreshTests` holds every fixture it refreshes to that, and these are the
//  cases where patching could plausibly diverge — a graft, a move, several
//  refreshes running on, and the renumbering no map survives.
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore

@Suite("The child index")
struct ChildIndexTests {

    /// The first node the patched map and a freshly built one disagree about,
    /// or `nil` when they agree everywhere.
    ///
    /// Order counts as well as membership: a node appended by a refresh is
    /// numbered after everything already in the index, so it belongs at the
    /// end of its parent's list, which is where a rebuild puts it too.
    static func firstDisagreement(between map: ChildIndex, and inventory: Inventory) -> Int? {
        let rebuilt = ChildIndex(inventory)
        return (0..<inventory.count).first { node in
            Array(map.children(of: Int32(node))) != Array(rebuilt.children(of: Int32(node)))
        }
    }

    @Test("a file that moved between two folders in one refresh leaves one map")
    func movedFileLeavesTheMapWhole() throws {
        var fixture = try FixtureTree(name: "refresh-map-move")
        defer { fixture.remove() }
        try fixture.file("Downloads/reel.mov", bytes: 40_000)
        // Downloads keeps something, so that emptying it does not drag in the
        // separate matter of a folder's date outliving its newest file.
        try fixture.file("Downloads/notes.txt", bytes: 64)
        try fixture.file("Archive/older.mov", bytes: 8192)

        var inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        var children: ChildIndex? = ChildIndex(inventory)
        try FileManager.default.moveItem(
            at: fixture.root.appending(path: "Downloads/reel.mov"),
            to: fixture.root.appending(path: "Archive/reel.mov")
        )
        let outcome = InventoryRefresh.apply(
            dirtyPaths: [
                fixture.root.appending(path: "Downloads").path(percentEncoded: false),
                fixture.root.appending(path: "Archive").path(percentEncoded: false),
            ],
            to: &inventory,
            children: &children
        )
        #expect(outcome.added == 1)
        #expect(outcome.removed == 1)

        // The old name is a tombstone and stays in its folder's list, exactly
        // as a rebuild would leave it; the new one is at the end of the other.
        #expect(Self.firstDisagreement(between: try #require(children), and: inventory) == nil)
        let rescanned = try DirectoryScanner.scan(root: fixture.root).get().inventory
        #expect(RefreshCheck.Shape(inventory) == RefreshCheck.Shape(rescanned))
    }

    @Test("several refreshes in a row leave the map as good as a rebuild")
    func repeatedRefreshesKeepTheMapTrue() throws {
        var fixture = try FixtureTree(name: "refresh-map-repeat")
        defer { fixture.remove() }
        try fixture.grow(directories: 4, filesPerDirectory: 3, bytes: 1024)

        var inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        var children: ChildIndex? = ChildIndex(inventory)

        for round in 0..<5 {
            try fixture.file("branch-0/leaf-0/round-\(round).dat", bytes: 2048)
            try fixture.file("branch-0/leaf-\(round % 4)/nested-\(round)/deep.dat", bytes: 4096)
            let outcome = InventoryRefresh.apply(
                dirtyPaths: [
                    fixture.root.appending(path: "branch-0/leaf-0").path(percentEncoded: false),
                    fixture.root
                        .appending(path: "branch-0/leaf-\(round % 4)")
                        .path(percentEncoded: false),
                ],
                to: &inventory,
                children: &children
            )
            #expect(!outcome.isEmpty)
            // Patched five times over without a rebuild in between.
            #expect(Self.firstDisagreement(between: try #require(children), and: inventory) == nil)
        }

        let rescanned = try DirectoryScanner.scan(root: fixture.root).get().inventory
        #expect(RefreshCheck.Shape(inventory) == RefreshCheck.Shape(rescanned))
    }

    @Test("a folder that has just arrived can be found by path")
    func graftedFolderResolves() throws {
        var fixture = try FixtureTree(name: "refresh-map-resolve")
        defer { fixture.remove() }
        try fixture.file("existing/file.bin", bytes: 1024)

        var inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        var children: ChildIndex? = ChildIndex(inventory)
        try fixture.file("existing/arrived/deeper/reel.mov", bytes: 90_000)

        _ = InventoryRefresh.apply(
            dirtyPaths: [fixture.root.appending(path: "existing").path(percentEncoded: false)],
            to: &inventory,
            children: &children
        )
        // Resolving a path walks down this map. A map that did not learn about
        // the graft would report the new folder as outside the scanned scope,
        // and the next change inside it would be dropped as unresolved.
        let map = try #require(children)
        let deeper = fixture.root.appending(path: "existing/arrived/deeper")
        let node = try #require(map.node(for: deeper.path(percentEncoded: false), in: inventory))
        #expect(inventory.name(of: Int(node)) == "deeper")
        #expect(map.children(of: node).count == 1)
    }

    @Test("a refresh that renumbers the index hands back no map at all")
    func compactionDropsTheMap() throws {
        var fixture = try FixtureTree(name: "refresh-map-compact")
        defer { fixture.remove() }
        try fixture.file("kept/one.bin", bytes: 1024)
        for index in 0..<4200 {
            try fixture.file("doomed/file-\(index).bin", bytes: 16)
        }

        var inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        var children: ChildIndex? = ChildIndex(inventory)
        try FileManager.default.removeItem(at: fixture.root.appending(path: "doomed"))

        _ = InventoryRefresh.apply(
            dirtyPaths: [fixture.root.path(percentEncoded: false)],
            to: &inventory,
            children: &children
        )
        // Enough tombstones to be worth reclaiming, which renumbers every
        // node — and a map of where things used to be is worse than none.
        #expect(inventory.removedCount == 0)
        #expect(children == nil)

        let rescanned = try DirectoryScanner.scan(root: fixture.root).get().inventory
        #expect(RefreshCheck.Shape(inventory) == RefreshCheck.Shape(rescanned))
    }

    @Test("a map patched past the point of being worth carrying asks to be rebuilt")
    func theOverlayIsCapped() {
        let inventory = ThroughputTests.syntheticTree(entries: 20_000)
        var map = ChildIndex(inventory)
        #expect(!map.wantsRebuild)

        // Rows are what cost: each one holds a folder's whole list, and each
        // one is a hash lookup during any walk of the tree. Thousands of files
        // arriving in a handful of folders is cheap; thousands of folders each
        // gaining one is what the cap is about.
        for owner in 1...4096 {
            map.add(Int32(inventory.count + owner), to: Int32(owner))
        }
        #expect(!map.wantsRebuild)
        map.add(Int32(inventory.count + 4097), to: 4097)
        #expect(map.wantsRebuild)
    }

    @Test("a map built for some other state of the index is refused, not read")
    func staleMapIsNotTrusted() throws {
        var fixture = try FixtureTree(name: "refresh-map-stale")
        defer { fixture.remove() }
        try fixture.file("folder/one.bin", bytes: 1024)
        try fixture.file("folder/two.bin", bytes: 2048)
        try fixture.file("folder/three.bin", bytes: 4096)

        var inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let before = ChildIndex(inventory)

        // Renumber behind its back, the way a compaction does.
        try FileManager.default.removeItem(at: fixture.root.appending(path: "folder/one.bin"))
        _ = InventoryRefresh.apply(
            dirtyPaths: [fixture.root.appending(path: "folder").path(percentEncoded: false)],
            to: &inventory
        )
        inventory = inventory.compacted()

        try fixture.file("folder/four.bin", bytes: 8192)
        var stale: ChildIndex? = before
        _ = InventoryRefresh.apply(
            dirtyPaths: [fixture.root.appending(path: "folder").path(percentEncoded: false)],
            to: &inventory,
            children: &stale
        )
        // Had it been read rather than refused, it would have named nodes that
        // moved, and the refresh would have matched the arriving file against
        // whatever now stands where the map says its neighbours were.
        let rescanned = try DirectoryScanner.scan(root: fixture.root).get().inventory
        #expect(RefreshCheck.Shape(inventory) == RefreshCheck.Shape(rescanned))
        #expect(Self.firstDisagreement(between: try #require(stale), and: inventory) == nil)
    }

    /// The tripwire used to be "do these have the same number of nodes", and
    /// two scans of a tree nobody touched have exactly that in common — while
    /// numbering it differently, because batches are appended in whatever
    /// order the workers finish. A map that passed on the count alone then
    /// answered with another folder's children, and the refresh that trusted
    /// it tombstoned files that were really there.
    ///
    /// The agent reached this through `adoptForeignIndexes`, which takes the
    /// index the app just wrote while holding a map of its own.
    @Test("a map does not account for a different scan of the same tree")
    func mapIsRefusedAcrossScans() throws {
        var fixture = try FixtureTree(name: "childindex-across-scans")
        defer { fixture.remove() }
        for branch in 0..<6 {
            for leaf in 0..<8 {
                try fixture.file("branch-\(branch)/leaf-\(leaf).bin", bytes: 512)
            }
        }

        let first = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let second = try DirectoryScanner.scan(root: fixture.root).get().inventory

        // Nothing changed on disk between them, so the count cannot tell them
        // apart — which is the whole point.
        #expect(first.count == second.count)
        #expect(first.generation != second.generation)

        let map = ChildIndex(first)
        #expect(map.accounts(for: first))
        #expect(!map.accounts(for: second))

        // And a map still accounts for the index it was built from after that
        // index is appended to, or every refresh would rebuild one.
        var grown = first
        var carried: ChildIndex? = map
        try fixture.file("branch-0/extra.bin", bytes: 64)
        let dirty = fixture.root.appending(path: "branch-0").path(percentEncoded: false)
        _ = InventoryRefresh.apply(dirtyPaths: [dirty], to: &grown, children: &carried)
        #expect(carried?.accounts(for: grown) == true)
    }
}
