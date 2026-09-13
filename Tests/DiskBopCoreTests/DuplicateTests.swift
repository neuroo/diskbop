//
//  DuplicateTests.swift
//  DiskBopCoreTests
//

import Foundation
import Testing
@testable import DiskBopCore
import DiskBopFixtures

@Suite("Duplicates")
struct DuplicateTests {

    /// Bytes that are the same every time for the same seed, and different for
    /// a different one — so "identical" and "same size but not identical" are
    /// both easy to build.
    private func bytes(_ count: Int, seed: UInt8) -> Data {
        var data = Data(count: count)
        for index in stride(from: 0, to: count, by: 97) {
            data[index] = seed &+ UInt8(index % 251)
        }
        return data
    }

    private func write(_ fixture: inout FixtureTree, _ relative: String, _ data: Data) throws {
        let url = fixture.root.appending(path: relative)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url)
    }

    private func scan(_ fixture: FixtureTree) throws -> (Inventory, Duplicates.Report) {
        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let candidates = Duplicates.candidates(
            in: inventory,
            children: ChildIndex(inventory),
            minimumBytes: 0
        )
        return (inventory, DuplicateScan.run(candidates))
    }

    @Test("Two files with the same bytes are one group, whatever they are called")
    func findsRealDuplicates() throws {
        var fixture = try FixtureTree(name: "dup-real")
        defer { fixture.remove() }
        let content = bytes(300_000, seed: 7)
        try write(&fixture, "Downloads/holiday.mov", content)
        try write(&fixture, "Archive/2019/reel-final.mov", content)
        // Same size, different bytes: the ends differ, so this never gets read
        // in full.
        try write(&fixture, "Archive/other.mov", bytes(300_000, seed: 9))

        let (inventory, report) = try scan(fixture)
        #expect(report.groups.count == 1)
        let group = try #require(report.groups.first)
        #expect(group.count == 2)

        let names = Set(group.nodes.map { inventory.name(of: Int($0)) })
        #expect(names == ["holiday.mov", "reel-final.mov"])
        #expect(group.bytes == 300_000)
        // One of them can go, and that frees its bytes.
        #expect(group.recoverable == 300_000)
        #expect(report.recoverable == 300_000)
        #expect(report.duplicateFiles == 1)
    }

    @Test("Files of different sizes are never opened at all")
    func sizeRulesThemOut() throws {
        var fixture = try FixtureTree(name: "dup-sizes")
        defer { fixture.remove() }
        try write(&fixture, "a.bin", bytes(10_000, seed: 1))
        try write(&fixture, "b.bin", bytes(10_001, seed: 1))
        try write(&fixture, "c.bin", bytes(10_002, seed: 1))

        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let candidates = Duplicates.candidates(
            in: inventory,
            children: ChildIndex(inventory),
            minimumBytes: 0
        )
        // Nothing shares a size, so nothing is a candidate and nothing is read.
        #expect(candidates.isEmpty)
        #expect(Duplicates.work(candidates).files == 0)
    }

    /// The thing that makes this worth more than a duplicate finder.
    @Test("A clone is a real duplicate that frees nothing, and says so")
    func clonesFreeNothing() throws {
        var fixture = try FixtureTree(name: "dup-clone")
        defer { fixture.remove() }
        let content = bytes(200_000, seed: 3)
        try write(&fixture, "Movies/reel.mov", content)

        let copy = Process()
        copy.executableURL = URL(filePath: "/bin/cp")
        copy.arguments = [
            "-c",
            fixture.root.appending(path: "Movies/reel.mov").path(percentEncoded: false),
            fixture.root.appending(path: "Movies/reel copy.mov").path(percentEncoded: false),
        ]
        try copy.run()
        copy.waitUntilExit()
        try #require(copy.terminationStatus == 0)

        let (inventory, report) = try scan(fixture)
        let group = try #require(report.groups.first)
        #expect(group.count == 2)
        // Identical, yes — and one set of bytes with two names, so removing
        // either frees nothing until both are gone.
        #expect(group.sharingStorage.count == 1)
        #expect(group.recoverable == 0)
        #expect(report.recoverable == 0)
        _ = inventory
    }

    @Test("A hard link's second name is the same: real, and worth nothing to remove")
    func hardLinksFreeNothing() throws {
        var fixture = try FixtureTree(name: "dup-link")
        defer { fixture.remove() }
        try write(&fixture, "one.bin", bytes(120_000, seed: 5))
        try fixture.hardLink("two.bin", to: "one.bin")

        let (_, report) = try scan(fixture)
        let group = try #require(report.groups.first)
        #expect(group.count == 2)
        #expect(group.recoverable == 0)
    }

    @Test("A symbolic link is a name, and is never compared with what it points at")
    func symlinksAreNotDuplicates() throws {
        var fixture = try FixtureTree(name: "dup-symlink")
        defer { fixture.remove() }
        try write(&fixture, "real.bin", bytes(80_000, seed: 11))
        try fixture.symbolicLink("link.bin", to: "real.bin")

        let (_, report) = try scan(fixture)
        #expect(report.isEmpty)
    }

    @Test("Same size and same ends, different middle, is not a duplicate")
    func theMiddleMatters() throws {
        var fixture = try FixtureTree(name: "dup-middle")
        defer { fixture.remove() }
        var left = bytes(400_000, seed: 2)
        var right = left
        // Identical ends, one byte different in the middle — the case a
        // sample cannot catch and a full read must.
        right[200_000] = right[200_000] &+ 1
        left[199_999] = left[199_999]
        try write(&fixture, "left.bin", left)
        try write(&fixture, "right.bin", right)

        let (_, report) = try scan(fixture)
        #expect(report.isEmpty)
        // Both were read in full to be sure, which is the price of being sure.
        #expect(report.filesRead == 2)
    }

    @Test("Three copies are one group, and two of them can go")
    func threeCopies() throws {
        var fixture = try FixtureTree(name: "dup-three")
        defer { fixture.remove() }
        let content = bytes(90_000, seed: 13)
        for name in ["a/one.bin", "b/two.bin", "c/three.bin"] {
            try write(&fixture, name, content)
        }

        let (_, report) = try scan(fixture)
        let group = try #require(report.groups.first)
        #expect(group.count == 3)
        #expect(group.recoverable == 180_000)
        #expect(report.duplicateFiles == 2)
    }

    @Test("A file that lives only in iCloud is skipped and counted, never read")
    func cloudOnlyIsLeftAlone() throws {
        var fixture = try FixtureTree(name: "dup-cloud")
        defer { fixture.remove() }
        let content = bytes(50_000, seed: 17)
        try write(&fixture, "here.bin", content)
        try write(&fixture, "cloud.bin", content)

        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let candidates = Duplicates.candidates(
            in: inventory,
            children: ChildIndex(inventory),
            minimumBytes: 0
        )
        let cloud = try #require((1..<inventory.count).first {
            inventory.name(of: $0) == "cloud.bin"
        })
        let report = DuplicateScan.run(candidates, isCloudOnly: { $0 == Int32(cloud) })

        #expect(report.skippedCloudOnly == 1)
        #expect(report.isEmpty)
    }

    @Test("Stopping leaves what it had found and says it stopped")
    func stopping() throws {
        var fixture = try FixtureTree(name: "dup-stop")
        defer { fixture.remove() }
        let content = bytes(60_000, seed: 19)
        try write(&fixture, "one.bin", content)
        try write(&fixture, "two.bin", content)

        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let candidates = Duplicates.candidates(
            in: inventory,
            children: ChildIndex(inventory),
            minimumBytes: 0
        )
        let report = DuplicateScan.run(candidates, isCancelled: { true })
        #expect(report.wasStopped)
        #expect(report.isEmpty)
    }

    @Test("A file that cannot be read is counted, never called unique")
    func unreadableIsCounted() throws {
        var fixture = try FixtureTree(name: "dup-unreadable")
        defer { fixture.remove() }
        let content = bytes(40_000, seed: 23)
        try write(&fixture, "one.bin", content)
        try write(&fixture, "two.bin", content)

        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let candidates = Duplicates.candidates(
            in: inventory,
            children: ChildIndex(inventory),
            minimumBytes: 0
        )
        let report = DuplicateScan.run(candidates, read: { path, offset, length in
            if path.hasSuffix("two.bin") { throw CocoaError(.fileReadNoPermission) }
            return try DuplicateScan.read(path, offset: offset, length: length)
        })
        #expect(report.unreadable == 1)
        #expect(report.isEmpty)
    }

    /// The arithmetic that is easy to get wrong: three identical files where
    /// two of them are one set of bytes. Removing "all but one" frees the
    /// space of exactly one of them, not two.
    @Test("A clone and a real copy in one group frees only the real one")
    func cloneAndCopyTogether() throws {
        var fixture = try FixtureTree(name: "dup-mixed")
        defer { fixture.remove() }
        let content = bytes(150_000, seed: 29)
        try write(&fixture, "original.bin", content)
        // A third file with the same bytes, written separately: real space.
        try write(&fixture, "elsewhere/copy.bin", content)

        let copy = Process()
        copy.executableURL = URL(filePath: "/bin/cp")
        copy.arguments = [
            "-c",
            fixture.root.appending(path: "original.bin").path(percentEncoded: false),
            fixture.root.appending(path: "clone.bin").path(percentEncoded: false),
        ]
        try copy.run()
        copy.waitUntilExit()
        try #require(copy.terminationStatus == 0)

        let (_, report) = try scan(fixture)
        let group = try #require(report.groups.first)
        #expect(group.count == 3)
        #expect(group.sharingStorage.count == 1)
        // Two of the three names are one set of bytes. Keeping one of each
        // *set* is what frees anything, so it is one file's worth, not two.
        #expect(group.recoverable == 150_000)
        #expect(report.duplicateFiles == 2)
    }

    @Test("Tiny files are beneath this feature's notice")
    func tinyFilesAreSkipped() throws {
        var fixture = try FixtureTree(name: "dup-tiny")
        defer { fixture.remove() }
        try write(&fixture, "a.txt", Data("hello".utf8))
        try write(&fixture, "b.txt", Data("hello".utf8))

        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let candidates = Duplicates.candidates(in: inventory, children: ChildIndex(inventory))
        #expect(candidates.isEmpty)
    }
}
