//
//  RefreshTests.swift
//  DiskBopCoreTests
//
//  A refresh must leave the index in the state a full rescan would have
//  produced. Every test here changes a fixture, refreshes, and compares
//  against a fresh scan of the same tree — because carrying deltas up a branch
//  is exactly the kind of arithmetic that drifts silently.
//
//  The same discipline covers the parent-to-children map, which a refresh
//  patches as it appends rather than rebuilding: every test that refreshes
//  also holds the patched map against a freshly built one, node by node.
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore

@Suite("Refresh")
struct RefreshTests {

    @Test("a new file appears with the right size, and its folders grow")
    func newFile() throws {
        try RefreshCheck.check(
            "refresh-add",
            build: { try $0.grow(directories: 4, filesPerDirectory: 3, bytes: 2048) },
            change: { try $0.file("branch-0/leaf-0/new-arrival.mov", bytes: 900_000) },
            dirty: ["branch-0/leaf-0"],
            expecting: { outcome in
                #expect(outcome.added == 1)
                #expect(outcome.removed == 0)
                #expect(outcome.allocatedDelta > 0)
                #expect(outcome.directoriesRead == 1)
            }
        )
    }

    @Test("a deleted file goes, and its folders shrink by exactly what it held")
    func deletedFile() throws {
        try RefreshCheck.check(
            "refresh-delete",
            build: {
                try $0.grow(directories: 4, filesPerDirectory: 3, bytes: 2048)
                try $0.file("branch-0/leaf-0/doomed.bin", bytes: 500_000)
            },
            change: { fixture in
                try FileManager.default.removeItem(
                    at: fixture.root.appending(path: "branch-0/leaf-0/doomed.bin")
                )
            },
            dirty: ["branch-0/leaf-0"],
            expecting: { #expect($0.removed == 1) }
        )
    }

    @Test("a file that grew is carried up to every folder above it")
    func resizedFile() throws {
        try RefreshCheck.check(
            "refresh-resize",
            build: { try $0.file("deep/deeper/deepest/growing.dat", bytes: 4096) },
            change: { try $0.file("deep/deeper/deepest/growing.dat", bytes: 4_000_000) },
            dirty: ["deep/deeper/deepest"],
            expecting: { #expect($0.changed == 1) }
        )
    }

    @Test("a whole new folder is scanned and spliced in")
    func newFolder() throws {
        try RefreshCheck.check(
            "refresh-new-folder",
            build: { try $0.file("existing/file.bin", bytes: 1024) },
            change: { fixture in
                for index in 0..<12 {
                    try fixture.file("existing/fresh/sub-\(index % 3)/file-\(index).mov", bytes: 60_000)
                }
            },
            dirty: ["existing"],
            expecting: { #expect($0.added == 16) }
        )
    }

    @Test("a deleted folder takes its whole subtree with it")
    func deletedFolder() throws {
        try RefreshCheck.check(
            "refresh-delete-folder",
            build: {
                try $0.grow(directories: 8, filesPerDirectory: 5, bytes: 1000)
                try $0.file("doomed/a/one.bin", bytes: 70_000)
                try $0.file("doomed/b/two.bin", bytes: 80_000)
            },
            change: { fixture in
                try FileManager.default.removeItem(at: fixture.root.appending(path: "doomed"))
            },
            dirty: [""],
            expecting: { #expect($0.removed == 5) }
        )
    }

    @Test("a name reused for different bytes becomes a different file")
    func replacedFile() throws {
        try RefreshCheck.check(
            "refresh-replace",
            build: { try $0.file("folder/same-name.bin", bytes: 1024) },
            change: { fixture in
                let url = fixture.root.appending(path: "folder/same-name.bin")
                try FileManager.default.removeItem(at: url)
                try fixture.file("folder/same-name.bin", bytes: 2_000_000)
            },
            dirty: ["folder"],
            // A different file, not the same one resized — which is the whole
            // claim, and what a later Trash operation's identity check rests
            // on. Comparing against a rescan alone would not tell the two
            // apart, since both end with one file of two megabytes.
            expecting: {
                #expect($0.removed == 1)
                #expect($0.added == 1)
                #expect($0.changed == 0)
            }
        )
    }

    @Test("a folder that was deleted takes its contents with it")
    func folderWasDeleted() throws {
        var fixture = try FixtureTree(name: "refresh-deleted")
        defer { fixture.remove() }
        try fixture.file("open/file.bin", bytes: 4096)

        var inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        #expect(inventory.isCompletelyCovered)

        try FileManager.default.removeItem(at: fixture.root.appending(path: "open"))
        let outcome = InventoryRefresh.apply(
            dirtyPaths: [fixture.root.appending(path: "open").path(percentEncoded: false)],
            to: &inventory
        )
        #expect(outcome.removed == 2)
        #expect(inventory.totalAllocated == 0)
        // Gone is not the same as unreadable: nothing is claimed to be missed.
        #expect(inventory.isCompletelyCovered)
    }

    @Test("refreshing a quiet tree changes nothing at all")
    func quietTreeIsUntouched() throws {
        var fixture = try FixtureTree(name: "refresh-quiet")
        defer { fixture.remove() }
        try fixture.grow(directories: 6, filesPerDirectory: 6, bytes: 3000)

        var inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let before = RefreshCheck.Shape(inventory)
        let outcome = InventoryRefresh.apply(
            dirtyPaths: [fixture.root.path(percentEncoded: false)], to: &inventory
        )
        #expect(outcome.isEmpty)
        #expect(RefreshCheck.Shape(inventory) == before)
    }

    @Test("compaction drops the tombstones and keeps everything else")
    func compactionPreservesContent() throws {
        var fixture = try FixtureTree(name: "refresh-compact")
        defer { fixture.remove() }
        try fixture.grow(directories: 6, filesPerDirectory: 8, bytes: 1024)
        try fixture.file("going/away/soon.bin", bytes: 300_000)

        var inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        try FileManager.default.removeItem(at: fixture.root.appending(path: "going"))
        _ = InventoryRefresh.apply(
            dirtyPaths: [fixture.root.path(percentEncoded: false)], to: &inventory
        )
        #expect(inventory.removedCount == 3)

        let compacted = inventory.compacted()
        #expect(compacted.removedCount == 0)
        #expect(compacted.count == inventory.count - 3)
        #expect(RefreshCheck.Shape(compacted) == RefreshCheck.Shape(inventory))

        let rescanned = try DirectoryScanner.scan(root: fixture.root).get().inventory
        #expect(RefreshCheck.Shape(compacted) == RefreshCheck.Shape(rescanned))
    }

    @Test("a change inside a folder is not lost because its parent was named too")
    func dirtyAncestorDoesNotSwallowItsChild() throws {
        // FSEvents routinely names a directory and its parent in one batch.
        // Skipping the child on the grounds that the parent covers it is
        // wrong: re-reading a parent lists the parent's own entries and learns
        // nothing about what changed inside a child that already existed.
        try RefreshCheck.check(
            "refresh-ancestor",
            build: { fixture in
                try fixture.file("a/b/file.bin", bytes: 4096)
                try fixture.file("a/sibling.bin", bytes: 1024)
            },
            change: { try $0.file("a/b/file.bin", bytes: 4_000_000) },
            dirty: ["a", "a/b"],
            expecting: { #expect($0.changed == 1) }
        )
    }

    @Test("three levels of change, all named at once")
    func everyNamedLevelIsRead() throws {
        try RefreshCheck.check(
            "refresh-levels",
            build: { fixture in
                try fixture.file("one/file.bin", bytes: 1024)
                try fixture.file("one/two/file.bin", bytes: 1024)
                try fixture.file("one/two/three/file.bin", bytes: 1024)
            },
            change: { fixture in
                try fixture.file("one/file.bin", bytes: 500_000)
                try fixture.file("one/two/file.bin", bytes: 400_000)
                try fixture.file("one/two/three/file.bin", bytes: 300_000)
            },
            dirty: ["one", "one/two", "one/two/three"],
            expecting: { #expect($0.changed == 3) }
        )
    }

    @Test("a new folder brings its unreadable corners with it")
    func graftedSubtreeKeepsItsHoles() throws {
        var fixture = try FixtureTree(name: "refresh-graft-denied")
        defer { fixture.remove() }
        try fixture.file("existing/file.bin", bytes: 1024)
        var inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        #expect(inventory.isCompletelyCovered)

        try fixture.file("existing/arrived/ok.bin", bytes: 2048)
        try fixture.unreadableDirectory("existing/arrived/locked")

        let dirty = [fixture.root.appending(path: "existing").path(percentEncoded: false)]
        _ = InventoryRefresh.apply(dirtyPaths: dirty, to: &inventory)

        // The subtree was scanned separately and spliced in. Its holes have to
        // travel with it, or the index claims to have seen everything.
        #expect(!inventory.isCompletelyCovered)
        #expect(inventory.unreadable.count == 1)
        let hole = try #require(inventory.unreadable.first)
        #expect(inventory.name(of: Int(hole.node)) == "locked")
        #expect(inventory.flags(of: 0).contains(.incompleteSubtree))

        let rescanned = try DirectoryScanner.scan(root: fixture.root).get().inventory
        #expect(RefreshCheck.Shape(inventory) == RefreshCheck.Shape(rescanned))
    }

    @Test("a folder replaced by a file of the same name becomes that file")
    func directoryBecameAFile() throws {
        var fixture = try FixtureTree(name: "refresh-swap")
        defer { fixture.remove() }
        try fixture.file("swap/thing/inside.bin", bytes: 8192)
        var inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory

        try FileManager.default.removeItem(at: fixture.root.appending(path: "swap/thing"))
        try fixture.file("swap/thing", bytes: 300_000)

        // Only the child is named — the folder that is now a file. Finding the
        // new file needs the parent's listing, which nothing else would ask
        // for.
        let dirty = [fixture.root.appending(path: "swap/thing").path(percentEncoded: false)]
        _ = InventoryRefresh.apply(dirtyPaths: dirty, to: &inventory)

        let rescanned = try DirectoryScanner.scan(root: fixture.root).get().inventory
        #expect(RefreshCheck.Shape(inventory) == RefreshCheck.Shape(rescanned))
        #expect(inventory.totalAllocated == fixture.allocatedBytes())
    }

    /// is what keeps folder totals truthful. When the carrier is the one that
    /// goes, the bytes are still on the disk and nothing counts them — so the
    /// disk read as smaller than it was until its next full scan.
    @Test("deleting the name that carried shared bytes hands them to a survivor")
    func removingTheCarrierPromotesASurvivor() throws {
        var fixture = try FixtureTree(name: "refresh-carrier")
        defer { fixture.remove() }
        try fixture.file("original.bin", bytes: 400_000)
        try fixture.hardLink("keep/second-name.bin", to: "original.bin")

        var inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let before = inventory.totalAllocated
        #expect(before > 0)

        try FileManager.default.removeItem(at: fixture.root.appending(path: "original.bin"))
        _ = InventoryRefresh.apply(
            dirtyPaths: [fixture.root.path(percentEncoded: false)], to: &inventory
        )

        // The bytes are still on the disk, so the index still counts them —
        // once, under the name that is left.
        #expect(inventory.totalAllocated == before)
        let survivor = try #require(
            (1..<inventory.count).first {
                inventory.name(of: $0) == "second-name.bin"
                    && !inventory.flags(of: $0).contains(.removed)
            }
        )
        #expect(inventory.allocatedSize[survivor] > 0)
        #expect(!inventory.flags(of: survivor).contains(.duplicateLink))

        // And it matches what a fresh scan of the same tree says.
        let rescanned = try DirectoryScanner.scan(root: fixture.root).get().inventory
        #expect(inventory.totalAllocated == rescanned.totalAllocated)
    }
}

@Suite("Forgetting what the app moved itself")
struct ForgetTests {

    /// Against a rescan, which is the rule everything in a refresh is held to:
    /// taking an item out by hand must leave the index exactly where reading
    /// the disk again would.
    @Test("the index matches a rescan of the same tree")
    func matchesARescan() throws {
        var fixture = try FixtureTree(name: "forget-rescan")
        defer { fixture.remove() }
        try fixture.file("keep/one.bin", bytes: 40_960)
        try fixture.file("keep/two.bin", bytes: 8_192)
        let doomed = try fixture.file("keep/big.bin", bytes: 400_000)
        try fixture.file("elsewhere/other.bin", bytes: 4_096)

        var inventory = try Scan.run(root: fixture.root).get().inventory
        var children: ChildIndex? = ChildIndex(inventory)
        let path = doomed.path(percentEncoded: false)

        try FileManager.default.removeItem(at: doomed)
        let gone = InventoryRefresh.forget(paths: [path], in: &inventory, children: &children)
        #expect(gone == 1)

        let fresh = try Scan.run(root: fixture.root).get().inventory
        #expect(inventory.totalAllocated == fresh.totalAllocated)
        #expect(inventory.totalLogical == fresh.totalLogical)
        #expect(inventory.count - inventory.removedCount == fresh.count)
    }

    /// A whole folder goes with everything under it, and the totals above it
    /// come down by what it held.
    @Test("a folder takes its contents with it")
    func aFolderTakesItsContents() throws {
        var fixture = try FixtureTree(name: "forget-folder")
        defer { fixture.remove() }
        try fixture.file("gone/a.bin", bytes: 40_960)
        try fixture.file("gone/deeper/b.bin", bytes: 81_920)
        try fixture.file("stays/c.bin", bytes: 4_096)

        var inventory = try Scan.run(root: fixture.root).get().inventory
        var children: ChildIndex? = ChildIndex(inventory)
        let folder = fixture.root.appending(path: "gone").path(percentEncoded: false)

        try FileManager.default.removeItem(at: URL(filePath: folder))
        _ = InventoryRefresh.forget(paths: [folder], in: &inventory, children: &children)

        let fresh = try Scan.run(root: fixture.root).get().inventory
        #expect(inventory.totalAllocated == fresh.totalAllocated)
        #expect(inventory.allocatedSize[0] == fresh.allocatedSize[0])
    }

    /// The refresh that follows has to be free to look at the same folder
    /// without noticing the removal a second time.
    @Test("forgetting twice does nothing the second time")
    func twiceIsOnce() throws {
        var fixture = try FixtureTree(name: "forget-twice")
        defer { fixture.remove() }
        let doomed = try fixture.file("one.bin", bytes: 40_960)
        var inventory = try Scan.run(root: fixture.root).get().inventory
        var children: ChildIndex? = ChildIndex(inventory)
        let path = doomed.path(percentEncoded: false)

        try FileManager.default.removeItem(at: doomed)
        #expect(InventoryRefresh.forget(paths: [path], in: &inventory, children: &children) == 1)
        let after = inventory.totalAllocated
        #expect(InventoryRefresh.forget(paths: [path], in: &inventory, children: &children) == 0)
        #expect(inventory.totalAllocated == after)
    }

    /// A path that is not in this index is not somebody else's node number.
    @Test("a path it has never seen is left alone")
    func unknownPathsAreIgnored() throws {
        var fixture = try FixtureTree(name: "forget-unknown")
        defer { fixture.remove() }
        try fixture.file("one.bin", bytes: 40_960)
        var inventory = try Scan.run(root: fixture.root).get().inventory
        var children: ChildIndex? = ChildIndex(inventory)
        let before = inventory.totalAllocated

        let gone = InventoryRefresh.forget(
            paths: ["/somewhere/else/entirely.bin", fixture.root.path(percentEncoded: false) + "/nope.bin"],
            in: &inventory,
            children: &children
        )
        #expect(gone == 0)
        #expect(inventory.totalAllocated == before)
    }
}
