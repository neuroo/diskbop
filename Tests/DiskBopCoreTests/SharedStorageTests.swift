//
//  SharedStorageTests.swift
//  DiskBopCoreTests
//

import Foundation
import Testing
@testable import DiskBopCore
import DiskBopFixtures

@Suite("Files that share their storage")
struct SharedStorageTests {

    /// `cp -c` is what Finder's Duplicate does: two names, one set of bytes,
    /// until one of them is edited.
    private func clone(_ source: URL, to target: URL) throws {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/cp")
        process.arguments = [
            "-c",
            source.path(percentEncoded: false),
            target.path(percentEncoded: false),
        ]
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
    }

    @Test("Two clones know about each other, and say what that means")
    func clonesAreFound() throws {
        var fixture = try FixtureTree(name: "clones-index")
        defer { fixture.remove() }
        let original = try fixture.file("Movies/reel.mov", bytes: 64_000)
        try fixture.file("Movies/other.mov", bytes: 8_000)
        try clone(original, to: fixture.root.appending(path: "Movies/reel copy.mov"))

        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let reel = try #require((1..<inventory.count).first {
            inventory.name(of: $0) == "reel.mov"
        })
        let copy = try #require((1..<inventory.count).first {
            inventory.name(of: $0) == "reel copy.mov"
        })
        let other = try #require((1..<inventory.count).first {
            inventory.name(of: $0) == "other.mov"
        })

        // The copy is the one carrying the flag: the original owns its bytes
        // and is found by being the file the copy points at.
        #expect(inventory.flags(of: copy).contains(.sharesStorage))
        #expect(!inventory.flags(of: other).contains(.sharesStorage))
        #expect(inventory.sharingStorage(with: reel) == [Int32(copy)])
        #expect(inventory.sharingStorage(with: copy) == [Int32(reel)])
        #expect(inventory.sharingStorage(with: other).isEmpty)
        #expect(inventory.sharesStorage(reel))
        #expect(!inventory.sharesStorage(other))

        let phrase = try #require(inventory.sharedStoragePhrase(for: reel))
        #expect(phrase.hasPrefix("Shares its storage with reel copy.mov."))
        #expect(phrase.contains("frees nothing until both are gone"))

        // The sizes are left exactly as the filesystem reports them: each
        // clone really does take its own storage the moment either is edited,
        // and a total that quietly halved would be wrong the other way.
        #expect(inventory.allocatedSize[reel] == inventory.allocatedSize[copy])
    }

    @Test("The clone table survives being written and read back")
    func throughASnapshot() throws {
        var fixture = try FixtureTree(name: "clones-snapshot")
        defer { fixture.remove() }
        let original = try fixture.file("a.bin", bytes: 32_000)
        try clone(original, to: fixture.root.appending(path: "b.bin"))

        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        // One entry, not two: only the copy points elsewhere.
        #expect(inventory.cloneIDs.count == 1)

        let read = try InventorySnapshot.decoded(try InventorySnapshot.encoded(inventory))
        #expect(read.cloneIDs == inventory.cloneIDs)
        let node = try #require((1..<read.count).first { read.name(of: $0) == "a.bin" })
        #expect(read.sharingStorage(with: node).count == 1)
    }

    @Test("An ordinary tree carries no clone table at all")
    func nothingToSay() throws {
        var fixture = try FixtureTree(name: "clones-none")
        defer { fixture.remove() }
        try fixture.file("a.bin", bytes: 4_000)
        try fixture.file("b.bin", bytes: 4_000)

        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        #expect(inventory.cloneIDs.isEmpty)
        let node = try #require((1..<inventory.count).first {
            inventory.name(of: $0) == "a.bin"
        })
        #expect(inventory.sharedStoragePhrase(for: node) == nil)
    }
}
