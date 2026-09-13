//
//  RefreshCheck.swift
//  DiskBopCoreTests
//
//  The one thing every refresh test asserts.
//
//  **A refresh must leave the index exactly as a full rescan would**, and the
//  patched child map must answer exactly as a rebuilt one would. Both are
//  checked here so that no test of a refresh can forget to, and so that the
//  suites which have grown their own themes — coverage, hard links — hold the
//  same line as the original.
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore

enum RefreshCheck {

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
    static func check(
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
}
