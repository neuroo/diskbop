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

    /// Everything still present, keyed by path, plus the totals. Tombstones
    /// are excluded: they are how the index remembers a hole, not content.
    struct Shape: Equatable {
        var entries: [String: String] = [:]
        var totalAllocated: Int64 = 0
        var totalLogical: Int64 = 0
        var liveCount = 0

        init(_ inventory: Inventory) {
            for node in 1..<max(inventory.count, 1) {
                guard !inventory.flags(of: node).contains(.removed) else { continue }
                entries[ScannerTests.relativePath(inventory, node)] = [
                    "\(inventory.logicalSize[node])",
                    "\(inventory.allocatedSize[node])",
                    "\(inventory.modified[node])",
                    "\(inventory.flags[node])",
                    "\(inventory.descendants[node])",
                    "\(inventory.fileID[node])",
                ].joined(separator: "/")
                liveCount += 1
            }
            totalAllocated = inventory.totalAllocated
            totalLogical = inventory.totalLogical
        }
    }

    /// Scans, applies `change`, refreshes the named directories, and requires
    /// the result to be identical to a full rescan.
    private func check(
        _ name: String,
        build: (inout FixtureTree) throws -> Void,
        change: (inout FixtureTree) throws -> Void,
        dirty: [String],
        expecting outcome: (RefreshOutcome) -> Void = { _ in }
    ) throws {
        var fixture = try FixtureTree(name: name)
        defer { fixture.remove() }
        try build(&fixture)

        var inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        try change(&fixture)

        let paths = dirty.map { relative in
            relative.isEmpty
                ? fixture.root.path(percentEncoded: false)
                : fixture.root.appending(path: relative).path(percentEncoded: false)
        }
        var children: ChildIndex? = ChildIndex(inventory)
        let result = InventoryRefresh.apply(
            dirtyPaths: paths, to: &inventory, children: &children
        )
        outcome(result)

        let rescanned = try DirectoryScanner.scan(root: fixture.root).get().inventory
        #expect(Shape(inventory) == Shape(rescanned))
        #expect(
            ChildIndexTests.firstDisagreement(
                between: try #require(children), and: inventory
            ) == nil
        )
    }

    @Test("a new file appears with the right size, and its folders grow")
    func newFile() throws {
        try check(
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
        try check(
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
        try check(
            "refresh-resize",
            build: { try $0.file("deep/deeper/deepest/growing.dat", bytes: 4096) },
            change: { try $0.file("deep/deeper/deepest/growing.dat", bytes: 4_000_000) },
            dirty: ["deep/deeper/deepest"],
            expecting: { #expect($0.changed == 1) }
        )
    }

    @Test("a whole new folder is scanned and spliced in")
    func newFolder() throws {
        try check(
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
        try check(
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
        try check(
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
        let before = Shape(inventory)
        let outcome = InventoryRefresh.apply(
            dirtyPaths: [fixture.root.path(percentEncoded: false)], to: &inventory
        )
        #expect(outcome.isEmpty)
        #expect(Shape(inventory) == before)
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
        #expect(Shape(compacted) == Shape(inventory))

        let rescanned = try DirectoryScanner.scan(root: fixture.root).get().inventory
        #expect(Shape(compacted) == Shape(rescanned))
    }

    @Test("a change inside a folder is not lost because its parent was named too")
    func dirtyAncestorDoesNotSwallowItsChild() throws {
        // FSEvents routinely names a directory and its parent in one batch.
        // Skipping the child on the grounds that the parent covers it is
        // wrong: re-reading a parent lists the parent's own entries and learns
        // nothing about what changed inside a child that already existed.
        try check(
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
        try check(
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

    @Test("a second name for shared bytes stays a second name across refreshes")
    func hardLinksStayDeduplicated() throws {
        var fixture = try FixtureTree(name: "refresh-links")
        defer { fixture.remove() }
        try fixture.file("links/original.bin", bytes: 400_000)
        try fixture.hardLink("links/second-name.bin", to: "links/original.bin")

        var inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let before = Shape(inventory)
        let dirty = [fixture.root.appending(path: "links").path(percentEncoded: false)]

        // Nothing changed on disk, so nothing may change in the index. Re-read,
        // the duplicate reports the file's real size, and adopting it would
        // count the same storage twice — every single refresh.
        let outcome = InventoryRefresh.apply(dirtyPaths: dirty, to: &inventory)
        #expect(outcome.isEmpty)
        #expect(Shape(inventory) == before)
        #expect(inventory.totalAllocated == fixture.allocatedBytes())
    }

    @Test("a hard link that arrives during a refresh is counted once")
    func arrivingHardLinkIsDeduplicated() throws {
        try check(
            "refresh-new-link",
            build: { try $0.file("links/original.bin", bytes: 400_000) },
            change: { try $0.hardLink("links/second-name.bin", to: "links/original.bin") },
            dirty: ["links"],
            expecting: { #expect($0.added == 1) }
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
        #expect(Shape(inventory) == Shape(rescanned))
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
        #expect(Shape(inventory) == Shape(rescanned))
        #expect(inventory.totalAllocated == fixture.allocatedBytes())
    }
}
