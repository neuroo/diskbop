//
//  RefreshLinkTests.swift
//  DiskBopCoreTests
//
//  A second name for one set of bytes, across a refresh.
//
//  "A second name for the same bytes is counted once" is the invariant, and
//  the arithmetic that keeps it true is the easiest in the index to get wrong
//  in a direction nobody notices: a folder total that is too small looks like
//  a disk with room on it.
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore

@Suite("Hard links across a refresh")
struct RefreshLinkTests {

    @Test("a second name for shared bytes stays a second name across refreshes")
    func hardLinksStayDeduplicated() throws {
        var fixture = try FixtureTree(name: "refresh-links")
        defer { fixture.remove() }
        try fixture.file("links/original.bin", bytes: 400_000)
        try fixture.hardLink("links/second-name.bin", to: "links/original.bin")

        var inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let before = RefreshCheck.Shape(inventory)
        let dirty = [fixture.root.appending(path: "links").path(percentEncoded: false)]

        // Nothing changed on disk, so nothing may change in the index. Re-read,
        // the duplicate reports the file's real size, and adopting it would
        // count the same storage twice — every single refresh.
        let outcome = InventoryRefresh.apply(dirtyPaths: dirty, to: &inventory)
        #expect(outcome.isEmpty)
        #expect(RefreshCheck.Shape(inventory) == before)
        #expect(inventory.totalAllocated == fixture.allocatedBytes())
    }

    @Test("a hard link that arrives during a refresh is counted once")
    func arrivingHardLinkIsDeduplicated() throws {
        try RefreshCheck.check(
            "refresh-new-link",
            build: { try $0.file("links/original.bin", bytes: 400_000) },
            change: { try $0.hardLink("links/second-name.bin", to: "links/original.bin") },
            dirty: ["links"],
            expecting: { #expect($0.added == 1) }
        )
    }

    @Test("A new link in another folder shares storage even if its original folder was quiet")
    func differentFolder() throws {
        var fixture = try FixtureTree(name: "different-folder")
        defer { fixture.remove() }
        try fixture.file("one/original.dat", bytes: 301_000)
        try fixture.file("two/unrelated.dat", bytes: 2048)
        var inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let baseline = inventory.totalAllocated
        try fixture.hardLink("two/link.dat", to: "one/original.dat")
        let dirty = [fixture.root.appending(path: "two").path]
        let changes = InventoryRefresh.apply(dirtyPaths: dirty, to: &inventory)
        #expect(inventory.totalAllocated == baseline)
        #expect(changes.allocatedDelta == 0)
        let children = ChildIndex(inventory)
        let link = try #require(children.node(for: dirty[0] + "/link.dat", in: inventory))
        #expect(inventory.flags(of: Int(link)).contains(.duplicateLink))

        let url = fixture.root.appending(path: "two/link.dat")
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 32)
        try handle.close()
        let edit = InventoryRefresh.apply(dirtyPaths: dirty, to: &inventory)
        let scanned = try DirectoryScanner.scan(root: fixture.root).get().inventory
        #expect(inventory.totalAllocated == scanned.totalAllocated)
        #expect(inventory.totalLogical == scanned.totalLogical)
        #expect(edit.allocatedDelta == scanned.totalAllocated - baseline)
    }

    @Test("Grafts containing links to existing files and deleted carriers match a full scan")
    func acrossGraft() throws {
        var fixture = try FixtureTree(name: "grafted-links")
        defer { fixture.remove() }
        try fixture.file("original.dat", bytes: 40_000)
        var inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let baseline = inventory.totalAllocated
        try fixture.file("fresh/seed.dat", bytes: 100)
        try fixture.hardLink("fresh/link.dat", to: "original.dat")
        let root = inventory.rootPath
        let added = InventoryRefresh.apply(dirtyPaths: [root], to: &inventory)
        #expect(inventory.totalAllocated == fixture.allocatedBytes())
        #expect(added.allocatedDelta == inventory.totalAllocated - baseline)
        try FileManager.default.removeItem(at: fixture.root.appending(path: "original.dat"))
        let removed = InventoryRefresh.apply(dirtyPaths: [root], to: &inventory)
        let fullScan = try DirectoryScanner.scan(root: fixture.root).get().inventory
        #expect(inventory.totalAllocated == fullScan.totalAllocated)
        #expect(removed.allocatedDelta == 0)
        try FileManager.default.removeItem(at: fixture.root.appending(path: "fresh"))
        let last = InventoryRefresh.apply(dirtyPaths: [root], to: &inventory)
        #expect(last.allocatedDelta == -baseline - added.allocatedDelta)
        #expect(inventory.totalAllocated == 0)
    }
}
