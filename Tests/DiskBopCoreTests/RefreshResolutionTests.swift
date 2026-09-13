//
//  RefreshResolutionTests.swift
//  DiskBopCoreTests
//
//  Turning the paths a change notification named into nodes, which is the step
//  before a refresh does any work. FSEvents reports paths on the whole
//  filesystem, so a path that is not ours has to be recognised as not ours —
//  and reported rather than quietly dropped, because an unresolved path is how
//  the app learns its index no longer describes the disk.
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore

@Suite("Resolving a changed path")
struct RefreshResolutionTests {

    @Test("a neighbouring disk whose name merely starts the same is not ours")
    func siblingPathIsNotResolved() throws {
        var fixture = try FixtureTree(name: "refresh-sibling")
        defer { fixture.remove() }
        try fixture.file("a.bin", bytes: 10)
        var inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory

        // "/…/refresh-sibling-UUID" and "/…/refresh-sibling-UUIDsub" share a
        // prefix and share nothing else. Matching on characters rather than on
        // a path component would re-read the wrong directory entirely.
        let sibling = fixture.root.path(percentEncoded: false) + "sub"
        try FileManager.default.createDirectory(
            at: URL(filePath: sibling), withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: URL(filePath: sibling)) }

        let outcome = InventoryRefresh.apply(dirtyPaths: [sibling], to: &inventory)
        #expect(outcome.unresolved == 1)
        #expect(outcome.isEmpty)
    }

    @Test("a path outside the scanned scope is reported, not guessed at")
    func foreignPathIsUnresolved() throws {
        var fixture = try FixtureTree(name: "refresh-foreign")
        defer { fixture.remove() }
        try fixture.file("a.bin", bytes: 10)
        var inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory

        let outcome = InventoryRefresh.apply(dirtyPaths: ["/somewhere/else"], to: &inventory)
        #expect(outcome.unresolved == 1)
        #expect(outcome.isEmpty)
    }
}
