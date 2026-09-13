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

    /// One name carries a hard link's storage and the rest carry zero, which
}
