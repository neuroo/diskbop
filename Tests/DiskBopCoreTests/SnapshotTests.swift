//
//  SnapshotTests.swift
//  DiskBopCoreTests
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore

@Suite("Snapshot")
struct SnapshotTests {

    private func temporaryFile() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "diskbop-snapshot-\(UUID().uuidString).idx")
    }

    @Test("a scanned tree survives a round trip unchanged")
    func roundTripPreservesEverything() throws {
        var fixture = try FixtureTree(name: "snapshot")
        defer { fixture.remove() }
        try fixture.grow(directories: 20, filesPerDirectory: 8, bytes: 1500)
        try fixture.file("Movies/holiday.mov", bytes: 700_000)
        try fixture.file(".hidden", bytes: 12)
        try fixture.hardLink("Movies/again.mov", to: "Movies/holiday.mov")
        try fixture.unreadableDirectory("locked")

        let original = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let file = temporaryFile()
        defer { try? FileManager.default.removeItem(at: file) }
        try InventorySnapshot.write(original, to: file)
        let restored = try InventorySnapshot.read(from: file)

        #expect(restored.count == original.count)
        #expect(restored.root == original.root)
        #expect(restored.deviceID == original.deviceID)
        #expect(restored.totalAllocated == original.totalAllocated)
        #expect(restored.totalLogical == original.totalLogical)
        #expect(restored.unreadable == original.unreadable)
        #expect(restored.memoryFootprint == original.memoryFootprint)

        for node in 0..<original.count {
            #expect(restored.name(of: node) == original.name(of: node), "name of \(node)")
            #expect(restored.parent[node] == original.parent[node], "parent of \(node)")
            #expect(restored.allocatedSize[node] == original.allocatedSize[node], "size of \(node)")
            #expect(restored.modified[node] == original.modified[node], "date of \(node)")
            #expect(restored.flags[node] == original.flags[node], "flags of \(node)")
            #expect(restored.fileID[node] == original.fileID[node], "identity of \(node)")
        }
        // And the restored index answers the same questions as the original.
        var query = FileQuery()
        query.minimumBytes = 100_000
        #expect(
            InventoryQuery.run(query, on: restored).matchCount
                == InventoryQuery.run(query, on: original).matchCount
        )
    }

    @Test("an empty scope round trips")
    func emptyRoundTrip() throws {
        let fixture = try FixtureTree(name: "empty")
        defer { fixture.remove() }
        let original = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let file = temporaryFile()
        defer { try? FileManager.default.removeItem(at: file) }

        try InventorySnapshot.write(original, to: file)
        let restored = try InventorySnapshot.read(from: file)
        #expect(restored.count == 1)
        #expect(restored.totalAllocated == 0)
    }

    @Test("a damaged file is refused rather than half-read")
    func damagedFileIsRefused() throws {
        var fixture = try FixtureTree(name: "damaged")
        defer { fixture.remove() }
        try fixture.grow(directories: 4, filesPerDirectory: 4)
        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory

        let file = temporaryFile()
        defer { try? FileManager.default.removeItem(at: file) }
        try InventorySnapshot.write(inventory, to: file)

        var bytes = try Data(contentsOf: file)
        bytes[bytes.count / 2] ^= 0xFF
        try bytes.write(to: file)
        #expect(throws: InventorySnapshot.SnapshotError.corrupt) {
            _ = try InventorySnapshot.read(from: file)
        }

        // Truncation is the more likely accident, and must fail the same way.
        try Data(bytes.prefix(bytes.count / 3)).write(to: file)
        #expect(throws: (any Error).self) { _ = try InventorySnapshot.read(from: file) }

        try Data("not an index at all, just some text".utf8).write(to: file)
        #expect(throws: InventorySnapshot.SnapshotError.notASnapshot) {
            _ = try InventorySnapshot.read(from: file)
        }
    }
}
