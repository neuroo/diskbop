//
//  DiskMapTests.swift
//  DiskBopCoreTests
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore

@Suite("Disk maps")
struct DiskMapTests {

    private func envelope(_ name: String = "Dad's Macintosh HD") -> DiskMap.Envelope {
        DiskMap.Envelope(
            from: "Dad's Mac",
            savedAt: Date(),
            diskName: name,
            total: 256_000_000_000,
            available: 18_400_000_000,
            scopePath: "/Users/dad",
            unreadableCount: 0
        )
    }

    @Test("a map opens as the same tree it was saved from")
    func roundTrip() throws {
        var fixture = try FixtureTree(name: "map-roundtrip")
        defer { fixture.remove() }
        try fixture.grow(directories: 10, filesPerDirectory: 5, bytes: 2048)
        try fixture.file("Movies/holiday.mov", bytes: 900_000)

        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let map = DiskMap(envelope: envelope(), inventory: inventory)
        let reopened = try DiskMap(decoding: try map.encoded())

        #expect(reopened.envelope == map.envelope)
        #expect(reopened.inventory.count == inventory.count)
        #expect(reopened.inventory.totalAllocated == inventory.totalAllocated)
        // And it is browsable, filterable, searchable like any other index.
        var query = FileQuery()
        query.searchText = "holiday"
        #expect(InventoryQuery.run(query, on: reopened.inventory).matchCount == 1)
    }

    @Test("a map carries no bookmark and no device id")
    func mapsCarryNothingPrivate() throws {
        var fixture = try FixtureTree(name: "map-private")
        defer { fixture.remove() }
        try fixture.file("a.bin", bytes: 1024)

        var inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        // A real index knows the device it came from. A map must not.
        #expect(inventory.deviceID != 0)
        inventory = Inventory(
            storage: InventoryStorage(), root: inventory.root, deviceID: 0, unreadable: []
        )

        let bytes = try DiskMap(envelope: envelope(), inventory: inventory).encoded()
        // The word "bookmark" and the alias magic Foundation uses never appear.
        #expect(!bytes.contains(Data("bookmark".utf8)))
        #expect(!bytes.contains(Data("book".utf8)))
        #expect(!bytes.contains(Data("alis".utf8)))
        let reopened = try DiskMap(decoding: bytes)
        #expect(reopened.inventory.deviceID == 0)
    }

    @Test("a damaged or foreign file is refused with a reason")
    func badFilesAreRefused() throws {
        var fixture = try FixtureTree(name: "map-bad")
        defer { fixture.remove() }
        try fixture.file("a.bin", bytes: 1024)
        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        var bytes = try DiskMap(envelope: envelope(), inventory: inventory).encoded()

        #expect(throws: DiskMap.MapError.notADiskMap) {
            _ = try DiskMap(decoding: Data("just a text file, honestly".utf8))
        }
        bytes[bytes.count - 20] ^= 0xFF
        #expect(throws: (any Error).self) { _ = try DiskMap(decoding: bytes) }
    }

    @Test("an old map says so")
    func staleMapsSaySo() throws {
        let fresh = envelope()
        #expect(fresh.agePhrase() == nil)

        let old = DiskMap.Envelope(
            from: "Dad's Mac",
            savedAt: Date().addingTimeInterval(-34 * 86_400),
            diskName: "Dad's Macintosh HD",
            total: 1,
            available: 1,
            scopePath: "/",
            unreadableCount: 0
        )
        #expect(try #require(old.agePhrase()).hasPrefix("This map is 34 days old"))
    }

    @Test("a flagged list round-trips and says nothing was moved")
    func flaggedListRoundTrip() {
        let text = FlaggedList.text(
            items: [("/Users/dad/Movies/one.mov", 900_000), ("/Users/dad/big.zip", 400_000)],
            mapName: "Dad's Macintosh HD",
            from: "Romain's Mac"
        )
        #expect(text.contains("Nothing has been moved."))
        #expect(text.contains("Open this in DiskBop on the Mac the map came from."))

        let entries = FlaggedList.entries(from: text)
        #expect(entries.map(\.path) == ["/Users/dad/Movies/one.mov", "/Users/dad/big.zip"])
        // The header is prose, not a path, and is not read back as an item.
        #expect(entries.count == 2)
    }
}
