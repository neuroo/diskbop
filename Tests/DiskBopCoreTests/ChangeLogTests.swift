//
//  ChangeLogTests.swift
//  DiskBopCoreTests
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore

@Suite("Change log")
struct ChangeLogTests {

    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func record(
        _ operation: FileChange.Operation,
        _ name: String,
        at path: String = "/disk/folder",
        ago days: Double = 0
    ) -> FileChange {
        FileChange(
            noticedAt: now.addingTimeInterval(-days * 86_400),
            previousCheck: now.addingTimeInterval(-days * 86_400 - 300),
            operation: operation,
            fileID: UInt64(abs(name.hashValue % 100_000)),
            parentFileID: 7,
            name: name,
            path: "\(path)/\(name)",
            allocatedSize: 1024,
            modified: 0
        )
    }

    @Test("a refresh reports what it saw, and a scan reports nothing")
    func refreshReportsChanges() throws {
        var fixture = try FixtureTree(name: "ring-refresh")
        defer { fixture.remove() }
        try fixture.file("folder/staying.bin", bytes: 900_000)
        try fixture.file("folder/going.bin", bytes: 900_000)

        let scan = try DirectoryScanner.scan(root: fixture.root).get()
        // A full scan has no "before", so it claims nothing happened.
        #expect(scan.statistics.entries > 0)
        var inventory = scan.inventory

        try FileManager.default.removeItem(at: fixture.root.appending(path: "folder/going.bin"))
        try fixture.file("folder/arrived.bin", bytes: 800_000)

        let outcome = InventoryRefresh.apply(
            dirtyPaths: [fixture.root.appending(path: "folder").path(percentEncoded: false)],
            to: &inventory
        )
        let names = Dictionary(
            outcome.changes.map { ($0.name, $0.operation) }, uniquingKeysWith: { first, _ in first }
        )
        #expect(names["going.bin"] == .removed)
        #expect(names["arrived.bin"] == .added)
        // Folders are left out: the snapshot diff reports those, and counting
        // them here too would report the same growth twice.
        #expect(!outcome.changes.contains { $0.name == "folder" })
    }

    @Test("every record carries the window it happened in, not a moment")
    func recordsCarryTheirWindow() throws {
        var fixture = try FixtureTree(name: "ring-window")
        defer { fixture.remove() }
        try fixture.file("a.bin", bytes: 900_000)
        var inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory

        let earlier = Date().addingTimeInterval(-600)
        try fixture.file("b.bin", bytes: 900_000)
        let outcome = InventoryRefresh.apply(
            dirtyPaths: [fixture.root.path(percentEncoded: false)],
            to: &inventory,
            previousCheck: earlier
        )
        let added = try #require(outcome.changes.first { $0.name == "b.bin" })
        // DiskBop knows when it looked and when it had last looked. It does
        // not know when the file actually arrived, and does not pretend to.
        #expect(added.previousCheck == earlier)
        #expect(added.noticedAt > earlier)
        #expect(added.rangePhrase.hasPrefix("last seen at"))
    }

    @Test("what disappeared is what went, newest first, scoped to a folder")
    func disappearedIsScoped() {
        var log = ChangeLog()
        log.append(contentsOf: [
            record(.removed, "old.bin", ago: 3),
            record(.removed, "new.bin", ago: 1),
            record(.trashed, "binned.bin", ago: 2),
            record(.added, "arrived.bin", ago: 1),
            record(.removed, "elsewhere.bin", at: "/disk/other"),
        ], now: now)

        let gone = log.disappeared(under: "/disk/folder")
        #expect(gone.map(\.name) == ["new.bin", "binned.bin", "old.bin"])
        // Something DiskBop moved itself is still an answer to "where did it
        // go", and says which it was.
        #expect(gone.first { $0.name == "binned.bin" }?.operation == .trashed)
        #expect(!gone.contains { $0.name == "elsewhere.bin" })
        #expect(!gone.contains { $0.name == "arrived.bin" })
    }

    @Test("a week, and no more")
    func retentionIsAWeek() {
        var log = ChangeLog()
        log.append(contentsOf: [
            record(.removed, "ancient.bin", ago: 9),
            record(.removed, "recent.bin", ago: 2),
        ], now: now)
        #expect(log.records.map(\.name) == ["recent.bin"])
    }

    @Test("recent changes are what the last few minutes did")
    func recentIsShort() {
        var log = ChangeLog()
        log.append(contentsOf: [
            record(.added, "now.bin", ago: 0),
            record(.added, "hours.bin", ago: 0.5),
        ], now: now)
        let recent = log.recent(within: 600, now: now)
        #expect(recent.map(\.name) == ["now.bin"])
    }

    @Test("a log survives a round trip and an unreadable one is simply empty")
    func roundTrip() {
        var log = ChangeLog()
        log.append(contentsOf: [
            record(.removed, "one.bin"),
            record(.trashed, "two with a longer name.bin"),
        ], now: now)

        #expect(ChangeLog(decoding: log.encoded()) == log)
        #expect(ChangeLog(decoding: Data("not a log".utf8)).isEmpty)
        #expect(ChangeLog(decoding: Data()).isEmpty)
    }
}
