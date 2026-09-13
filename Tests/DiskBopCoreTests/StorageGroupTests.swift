//
//  StorageGroupTests.swift
//  DiskBopCoreTests
//

import Darwin
import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore

@Suite("Storage groups")
struct StorageGroupTests {

    /// What Finder's Duplicate does: two names, one set of bytes, until one of
    /// them is written to.
    private func clone(_ source: URL, to destination: URL) throws {
        let made = clonefile(
            source.path(percentEncoded: false), destination.path(percentEncoded: false), 0
        )
        try #require(made == 0, "clonefile failed with \(errno)")
    }

    /// The map and the walk have to give the same answer for every entry, or
    /// the fast one is a different app's answer drawn quickly.
    @Test("the map answers exactly what walking the index answers")
    func mapMatchesTheWalk() throws {
        var fixture = try FixtureTree(name: "storage-groups")
        defer { fixture.remove() }
        // Clones, not hard links: `cloneIDs` is what APFS reports about two
        // files whose bytes are the same bytes, which is what Finder's
        // Duplicate makes and what this map is about.
        let original = try fixture.file("original.bin", bytes: 200_000)
        try fixture.file("deep/placeholder.bin", bytes: 16)
        try fixture.file("alone.bin", bytes: 50_000)
        try fixture.file("other/alone-too.bin", bytes: 60_000)
        try clone(original, to: fixture.root.appending(path: "copy.bin"))
        try clone(original, to: fixture.root.appending(path: "deep/another-copy.bin"))

        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let groups = StorageGroups(inventory)

        for node in 0..<inventory.count {
            let walked = inventory.sharingStorage(with: node).sorted()
            let mapped = groups.sharing(with: node, in: inventory).sorted()
            #expect(walked == mapped, "\(inventory.name(of: node))")
        }

        // And the fixture really did contain sharing, or this agrees about
        // nothing at all.
        let shared = (0..<inventory.count).filter { !groups.sharing(with: $0, in: inventory).isEmpty }
        #expect(shared.count >= 2)
    }

    /// The common case, and the one that has to cost nothing.
    @Test("a disk with nothing shared holds nothing")
    func nothingSharedIsFree() throws {
        var fixture = try FixtureTree(name: "storage-groups-none")
        defer { fixture.remove() }
        try fixture.file("a.bin", bytes: 1_024)
        try fixture.file("b/c.bin", bytes: 2_048)

        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let groups = StorageGroups(inventory)
        #expect(groups.isEmpty)
        for node in 0..<inventory.count {
            #expect(groups.sharing(with: node, in: inventory).isEmpty)
            #expect(!groups.shares(node, in: inventory))
        }
    }

    @Test("a node that is not there answers nothing rather than trapping")
    func outOfRangeIsSilent() throws {
        var fixture = try FixtureTree(name: "storage-groups-range")
        defer { fixture.remove() }
        try fixture.file("original.bin", bytes: 4_096)
        try fixture.hardLink("second.bin", to: "original.bin")

        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let groups = StorageGroups(inventory)
        #expect(groups.sharing(with: -1, in: inventory).isEmpty)
        #expect(groups.sharing(with: inventory.count, in: inventory).isEmpty)
    }
}
