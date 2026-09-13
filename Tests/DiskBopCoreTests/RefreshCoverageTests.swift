//
//  RefreshCoverageTests.swift
//  DiskBopCoreTests
//
//  What a refresh does about a folder it cannot read.
//
//  "Coverage is never overstated" is one of the invariants, and a refresh had
//  no way of changing coverage at all: any failure to open a directory was
//  read as "it is gone" and tombstoned the whole subtree, so a folder somebody
//  locked between two refreshes was reported as every file in it being
//  deleted. The test named for this case deleted the folder instead.
//

import Darwin
import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore

@Suite("Coverage across a refresh")
struct RefreshCoverageTests {

    /// The test this replaces was named for permission being taken away and
    /// deleted the folder instead — so the case it was written for never ran,
    /// and the refresh treated *any* failure to open as "gone" and tombstoned
    /// the whole subtree. A folder somebody locked between two refreshes was
    /// reported as every file in it being deleted.
    @Test("a folder that became unreadable stops claiming to be covered")
    func folderBecameUnreadable() throws {
        var fixture = try FixtureTree(name: "refresh-denied")
        defer { fixture.remove() }
        try fixture.file("locked/file.bin", bytes: 4096)
        try fixture.file("open/other.bin", bytes: 2048)

        var inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        #expect(inventory.isCompletelyCovered)
        let before = inventory.totalAllocated

        let locked = fixture.root.appending(path: "locked")
        let path = locked.path(percentEncoded: false)
        #expect(chmod(path, 0) == 0)
        // Restored before the fixture is removed, or the folder cannot be
        // deleted and the test leaves a directory nobody can open behind.
        defer { chmod(path, 0o755) }

        let outcome = InventoryRefresh.apply(dirtyPaths: [path], to: &inventory)

        // Nothing was deleted, and the file inside is still in the index.
        #expect(outcome.removed == 0)
        #expect(outcome.isEmpty)
        #expect(inventory.totalAllocated == before)

        // But the index no longer claims to have seen everything, and says
        // which folder it could not read and why.
        #expect(!inventory.isCompletelyCovered)
        #expect(inventory.unreadable.count == 1)
        #expect(inventory.unreadable.first?.errorCode == EACCES)
        let hole = try #require(inventory.unreadable.first)
        #expect(inventory.name(of: Int(hole.node)) == "locked")
        #expect(inventory.flags(of: Int(hole.node)).contains(.unreadable))
        #expect(inventory.flags(of: 0).contains(.incompleteSubtree))
    }

    /// And the way back. A folder left marked unreadable forever describes a
    /// floor on a total that is correct again.
    @Test("a folder that can be read again stops being a hole")
    func folderBecameReadableAgain() throws {
        var fixture = try FixtureTree(name: "refresh-undenied")
        defer { fixture.remove() }
        try fixture.file("locked/file.bin", bytes: 4096)

        var inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let locked = fixture.root.appending(path: "locked")
        let path = locked.path(percentEncoded: false)

        #expect(chmod(path, 0) == 0)
        _ = InventoryRefresh.apply(dirtyPaths: [path], to: &inventory)
        #expect(!inventory.isCompletelyCovered)

        #expect(chmod(path, 0o755) == 0)
        _ = InventoryRefresh.apply(dirtyPaths: [path], to: &inventory)
        #expect(inventory.isCompletelyCovered)
        #expect(inventory.unreadable.isEmpty)
        #expect(!inventory.flags(of: 0).contains(.incompleteSubtree))
    }
}
