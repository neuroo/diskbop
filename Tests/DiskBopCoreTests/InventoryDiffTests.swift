//
//  InventoryDiffTests.swift
//  DiskBopCoreTests
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore

@Suite("History")
struct InventoryDiffTests {

    private func scan(_ fixture: FixtureTree) throws -> Inventory {
        try DirectoryScanner.scan(root: fixture.root).get().inventory
    }

    private func change(_ diff: InventoryDiff, named name: String) -> InventoryDiff.FolderChange? {
        diff.changes.first { $0.name == name }
    }

    @Test("a folder that grew is reported with what it grew by")
    func growth() throws {
        var fixture = try FixtureTree(name: "diff-growth")
        defer { fixture.remove() }
        try fixture.file("Downloads/one.bin", bytes: 100_000)
        try fixture.file("Other/two.bin", bytes: 100_000)

        let before = DirectorySnapshot(of: try scan(fixture))
        try fixture.file("Downloads/big.bin", bytes: 5_000_000)
        let diff = InventoryDiff(from: before, to: try scan(fixture))

        let downloads = try #require(change(diff, named: "Downloads"))
        #expect(downloads.kind == .grew)
        #expect(try #require(downloads.delta) > 4_000_000)
        // A folder nothing happened in is not a change.
        #expect(change(diff, named: "Other") == nil)
        #expect(diff.bytesAdded > 4_000_000)
        #expect(diff.bytesRemoved == 0)
    }

    @Test("a folder that appeared and one that went are told apart")
    func appearanceAndDisappearance() throws {
        var fixture = try FixtureTree(name: "diff-appear")
        defer { fixture.remove() }
        try fixture.file("Going/one.bin", bytes: 200_000)

        let before = DirectorySnapshot(of: try scan(fixture))
        try FileManager.default.removeItem(at: fixture.root.appending(path: "Going"))
        try fixture.file("Arrived/two.bin", bytes: 300_000)
        let diff = InventoryDiff(from: before, to: try scan(fixture))

        #expect(change(diff, named: "Going")?.kind == .disappeared)
        #expect(change(diff, named: "Arrived")?.kind == .appeared)
        #expect(try #require(change(diff, named: "Arrived")?.delta) > 0)
        #expect(try #require(change(diff, named: "Going")?.delta) < 0)
    }

    @Test("a folder id reused for a different folder is gone plus new, never changed")
    func reusedIdentityIsNotAChange() throws {
        var fixture = try FixtureTree(name: "diff-reuse")
        defer { fixture.remove() }
        try fixture.file("Original/file.bin", bytes: 100_000)
        let inventory = try scan(fixture)
        let before = DirectorySnapshot(of: inventory)

        // The same file id, under the same parent, with a different name: what
        // a reused inode looks like. Joined on the id alone this reads as one
        // folder that changed; on the triple it reads as what it is.
        let original = try #require(before.folders.first { $0.name == "Original" })
        let reused = DirectorySnapshot.Folder(
            fileID: original.fileID,
            parentFileID: original.parentFileID,
            name: "Something else",
            allocatedSize: 900_000,
            logicalSize: 900_000,
            descendants: 1,
            flags: original.flags
        )
        let after = DirectorySnapshot(
            takenAt: Date(),
            rootPath: before.rootPath,
            isPartial: false,
            folders: before.folders.filter { $0.name != "Original" } + [reused]
        )

        let diff = InventoryDiff(from: before, to: after)
        #expect(change(diff, named: "Original")?.kind == .disappeared)
        #expect(change(diff, named: "Something else")?.kind == .appeared)
        #expect(!diff.changes.contains { $0.kind == .grew })
    }

    @Test("a folder unreadable on one side has no delta")
    func unreadableHasNoDelta() throws {
        var fixture = try FixtureTree(name: "diff-denied")
        defer { fixture.remove() }
        try fixture.file("Open/file.bin", bytes: 400_000)
        let before = DirectorySnapshot(of: try scan(fixture))

        try fixture.unreadableDirectory("Open/locked")
        let after = try scan(fixture)
        let diff = InventoryDiff(from: before, to: after)

        // Its total went up, but part of it could not be read, so the honest
        // answer is that we do not know — never a decrease from a floor.
        let open = try #require(change(diff, named: "Open"))
        #expect(open.kind == .unknown)
        #expect(open.delta == nil)
        #expect(diff.isPartial)
    }

    @Test("An update is counted once across every ancestor, even with simultaneous shrinkage")
    func netByDirectory() throws {
        var tree = try FixtureTree(name: "nested-diff")
        defer { tree.remove() }
        let gone = try tree.file("root/branch/leaf/old.bin", bytes: 800_000)
        let before = DirectorySnapshot(of: try scan(tree))
        try FileManager.default.removeItem(at: gone)
        try tree.file("root/branch/next/folder/new.bin", bytes: 4_000_000)
        try tree.file("root-file.bin", bytes: 45_000)
        let after = DirectorySnapshot(of: try scan(tree))
        let diff = InventoryDiff(from: before, to: after)
        #expect(diff.bytesAdded == after.totalAllocated)
        #expect(diff.bytesRemoved == before.totalAllocated)
        #expect(diff.bytesAdded - diff.bytesRemoved == after.totalAllocated - before.totalAllocated)
        #expect(change(diff, named: "root") != nil)
        #expect(change(diff, named: "branch") != nil)
        #expect(change(diff, named: "leaf")?.kind == .shrank)
    }

    @Test("when only an empty folder remains no bytes are counted as both moved and removed")
    func empty() throws {
        var tree = try FixtureTree(name: "nested-gone")
        defer { tree.remove() }
        try tree.file("a/b/c/old.bin", bytes: 800_000)
        let before = DirectorySnapshot(of: try scan(tree))
        try FileManager.default.removeItem(at: tree.root.appending(path: "a"))
        let diff = InventoryDiff(from: before, to: try scan(tree))
        #expect(diff.bytesAdded == 0)
        #expect(diff.bytesRemoved == before.totalAllocated)
    }

    @Test("a snapshot survives a round trip and refuses a damaged file")
    func snapshotRoundTrip() throws {
        var fixture = try FixtureTree(name: "diff-roundtrip")
        defer { fixture.remove() }
        try fixture.grow(directories: 12, filesPerDirectory: 4, bytes: 2048)
        try fixture.file("Packages/Thing.app/Contents/one.bin", bytes: 50_000)
        try fixture.file("Été/写真/📁 Album du week-end/test.jpg", bytes: 7_000)

        let snapshot = DirectorySnapshot(of: try scan(fixture))
        let restored = try #require(DirectorySnapshot(decoding: snapshot.encoded()))
        #expect(restored == snapshot)
        #expect(restored.folders.contains { $0.name == "Thing.app" && $0.isPackage })

        var damaged = snapshot.encoded()
        damaged[damaged.count / 2] ^= 0xFF
        #expect(DirectorySnapshot(decoding: damaged) == nil)
        #expect(DirectorySnapshot(decoding: Data("nonsense".utf8)) == nil)
    }

    @Test("only folders are kept, which is what makes a daily record affordable")
    func foldersOnly() throws {
        var fixture = try FixtureTree(name: "diff-size")
        defer { fixture.remove() }
        try fixture.grow(directories: 40, filesPerDirectory: 25, bytes: 512)

        let inventory = try scan(fixture)
        let snapshot = DirectorySnapshot(of: inventory)
        #expect(snapshot.folders.count < inventory.count / 4)
        // Every entry in it is a folder, and the root is in there too.
        #expect(snapshot.folders.allSatisfy {
            Inventory.Flags(rawValue: $0.flags).contains(.directory)
        })
        #expect(snapshot.folders.contains { $0.parentFileID == 0 })
    }
}

@Suite("Retention")
struct SnapshotRetentionTests {

    private let calendar = Calendar(identifier: .gregorian)
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func day(_ ago: Int) -> Date { now.addingTimeInterval(-Double(ago) * 86_400) }

    private func candidates(_ days: [Int], bytes: Int64 = 1 << 20) -> [SnapshotRetention.Candidate] {
        days.map { SnapshotRetention.Candidate(day: day($0), bytes: bytes) }
    }

    @Test("the last seven days are always kept")
    func recentDaysAreKept() {
        let keep = SnapshotRetention.keep(candidates(Array(0..<30)), now: now, calendar: calendar)
        for ago in 0..<7 {
            #expect(keep.contains(day(ago)), "day \(ago) should be kept")
        }
    }

    @Test("older days thin to one a week and then one a month")
    func olderDaysThin() {
        // Four hundred days, every day.
        let keep = SnapshotRetention.keep(candidates(Array(0..<400)), now: now, calendar: calendar)
        // Far fewer than four hundred, and enough to cover a year.
        #expect(keep.count < 30)
        #expect(keep.count >= 12)
        #expect(keep.contains(day(0)))
        // Nothing from beyond a year survives.
        #expect(!keep.contains(day(399)))
    }

    @Test("a pinned day is never dropped")
    func pinsSurvive() {
        var days = candidates(Array(0..<400))
        let pinned = day(365)
        days = days.map {
            $0.day == pinned
                ? SnapshotRetention.Candidate(day: $0.day, bytes: $0.bytes, isPinned: true)
                : $0
        }
        let keep = SnapshotRetention.keep(days, now: now, calendar: calendar)
        #expect(keep.contains(pinned))
    }

    @Test("over the cap, the oldest goes first and today always stays")
    func theCapDropsTheOldest() {
        // Thirty days at 20 MiB each, against a 100 MiB cap.
        let keep = SnapshotRetention.keep(
            candidates(Array(0..<30), bytes: 20 << 20),
            now: now,
            calendar: calendar,
            cap: 100 << 20
        )
        #expect(keep.contains(day(0)), "the most recent day is what history is for")
        #expect(keep.count < 30)
        // What survives fits.
        let kept = candidates(Array(0..<30), bytes: 20 << 20).filter { keep.contains($0.day) }
        #expect(kept.reduce(0) { $0 + $1.bytes } <= 100 << 20 || kept.count == 1)
    }

    @Test("nothing to keep is not a crash")
    func emptyIsFine() {
        #expect(SnapshotRetention.keep([], now: now, calendar: calendar).isEmpty)
    }
}

@Suite("What is inside a folder")
struct DiffInsideTests {

    /// Some filesystems report the root's parent as zero, and the root's own
    /// id can be zero too. A folder must never turn up inside itself: it shows
    /// as a nameless row the size of the whole disk.
    @Test("A folder is never inside itself")
    func neverItsOwnChild() {
        func folder(_ id: UInt64, parent: UInt64, name: String, size: Int64)
            -> DirectorySnapshot.Folder {
            DirectorySnapshot.Folder(
                fileID: id,
                parentFileID: parent,
                name: name,
                allocatedSize: size,
                logicalSize: size,
                descendants: 1,
                flags: Inventory.Flags.directory.rawValue
            )
        }
        let before = DirectorySnapshot(
            takenAt: Date(timeIntervalSinceReferenceDate: 0),
            rootPath: "/d",
            isPartial: false,
            folders: [folder(0, parent: 0, name: "", size: 100), folder(2, parent: 0, name: "A", size: 50)]
        )
        let after = DirectorySnapshot(
            takenAt: Date(timeIntervalSinceReferenceDate: 86_400),
            rootPath: "/d",
            isPartial: false,
            folders: [folder(0, parent: 0, name: "", size: 300), folder(2, parent: 0, name: "A", size: 250)]
        )

        let inside = InventoryDiff(from: before, to: after).inside(0)
        #expect(inside.map(\.name) == ["A"])
        #expect(!inside.contains { $0.name.isEmpty })
    }
}
