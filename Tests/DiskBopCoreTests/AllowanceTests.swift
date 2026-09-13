//
//  AllowanceTests.swift
//  DiskBopCoreTests
//

import Foundation
import Testing
@testable import DiskBopCore
import DiskBopFixtures

@Suite("Allowances")
struct AllowanceTests {

    /// A tree with two folders of known size, so the readings are arithmetic
    /// and not a guess.
    private func index(_ fixture: inout FixtureTree) throws -> (Inventory, ChildIndex) {
        try fixture.file("Downloads/big.dmg", bytes: 40_000)
        try fixture.file("Downloads/small.zip", bytes: 10_000)
        try fixture.file("Documents/notes.txt", bytes: 100)
        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        return (inventory, ChildIndex(inventory))
    }

    @Test("A folder under its allowance reads as so much of so much")
    func underTheLine() throws {
        var fixture = try FixtureTree(name: "allowance-under")
        defer { fixture.remove() }
        let (inventory, children) = try index(&fixture)
        let path = inventory.rootPath + "/Downloads"
        let readings = Allowances.readings(for: [path: 10_000_000], in: inventory, children: children)
        let reading = try #require(readings.first)
        #expect(!reading.isOver)
        #expect(Allowances.phrase(reading).hasSuffix("of \(ByteText.short(10_000_000)) allowance"))
        #expect(Allowances.cardLine(readings) == nil)
    }

    @Test("Over the line, the card names the largest and counts the rest")
    func overTheLine() throws {
        var fixture = try FixtureTree(name: "allowance-over")
        defer { fixture.remove() }
        let (inventory, children) = try index(&fixture)
        let downloads = inventory.rootPath + "/Downloads"
        let documents = inventory.rootPath + "/Documents"
        let readings = Allowances.readings(
            for: [downloads: 1_000, documents: 10],
            in: inventory,
            children: children
        )
        #expect(readings.first?.name == "Downloads")
        let line = try #require(Allowances.cardLine(readings))
        #expect(line.hasPrefix("Downloads is over its allowance by "))
        #expect(line.hasSuffix("· +1 more"))
    }

    @Test("A path that no longer resolves says the folder was not found")
    func missingFolder() throws {
        var fixture = try FixtureTree(name: "allowance-missing")
        defer { fixture.remove() }
        let (inventory, children) = try index(&fixture)
        let readings = Allowances.readings(
            for: [inventory.rootPath + "/Gone": 1_000],
            in: inventory,
            children: children
        )
        let reading = try #require(readings.first)
        #expect(reading.isMissing)
        #expect(Allowances.phrase(reading) == "folder not found")
        // Missing is not over: nothing is reported and nothing is notified.
        #expect(Allowances.crossings(readings, wereOver: []).newlyOver.isEmpty)
    }

    @Test("Crossing needs a 5% drop to clear, so a card cannot flap")
    func hysteresis() {
        func reading(_ used: Int64) -> Allowances.Reading {
            Allowances.Reading(path: "/d", limit: 1_000, used: used, isPartial: false, node: 1)
        }

        let first = Allowances.crossings([reading(1_001)], wereOver: [])
        #expect(first.newlyOver.count == 1)
        #expect(first.over == ["/d"])

        // Back under the line by a hair: still over, and still silent.
        let wobble = Allowances.crossings([reading(990)], wereOver: first.over)
        #expect(wobble.over == ["/d"])
        #expect(wobble.newlyOver.isEmpty)

        // Properly under: cleared, and the next crossing notifies again.
        let cleared = Allowances.crossings([reading(940)], wereOver: wobble.over)
        #expect(cleared.over.isEmpty)
        #expect(Allowances.crossings([reading(1_001)], wereOver: cleared.over).newlyOver.count == 1)
    }

    @Test("An unreadable folder below makes the figure a floor")
    func partialCoverage() {
        let reading = Allowances.Reading(
            path: "/d/Downloads",
            limit: 1_000,
            used: 4_000,
            isPartial: true,
            node: 1
        )
        #expect(Allowances.phrase(reading) == "over its allowance by at least \(ByteText.short(3_000))")
        #expect(Allowances.cardLine([reading])?.contains("at least") == true)
    }
}
