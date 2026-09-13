//
//  WeatherAttributionTests.swift
//  DiskBopCoreTests
//

import Foundation
import Testing
@testable import DiskBopCore

@Suite("What is doing the filling")
struct WeatherAttributionTests {

    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func snapshot(_ daysAgo: Double, _ folders: [(String, Int64)]) -> DirectorySnapshot {
        var list: [DirectorySnapshot.Folder] = [
            DirectorySnapshot.Folder(
                fileID: 1,
                parentFileID: 0,
                name: "",
                allocatedSize: folders.reduce(0) { $0 + $1.1 },
                logicalSize: 0,
                descendants: 10,
                flags: Inventory.Flags.directory.rawValue
            ),
        ]
        for (index, folder) in folders.enumerated() {
            list.append(DirectorySnapshot.Folder(
                fileID: UInt64(index + 2),
                parentFileID: 1,
                name: folder.0,
                allocatedSize: folder.1,
                logicalSize: 0,
                descendants: 2,
                flags: Inventory.Flags.directory.rawValue
            ))
        }
        return DirectorySnapshot(
            takenAt: now.addingTimeInterval(-daysAgo * 86_400),
            rootPath: "/d",
            isPartial: false,
            folders: list
        )
    }

    @Test("One folder responsible for most of it is named")
    func namesTheGrower() throws {
        let attribution = try #require(WeatherAttribution.of(
            [
                snapshot(6, [("Downloads", 10), ("Documents", 100)]),
                snapshot(0, [("Downloads", 10_000_000_000), ("Documents", 110)]),
            ],
            now: now
        ))
        #expect(attribution.name == "Downloads")
        #expect(attribution.sentence.hasPrefix("Most of it: Downloads, +"))
        #expect(attribution.sentence.hasSuffix("this week."))
    }

    @Test("Growth spread about is not pinned on anybody")
    func spreadOut() throws {
        let attribution = try #require(WeatherAttribution.of(
            [
                snapshot(6, [("A", 0), ("B", 0), ("C", 0), ("D", 0)]),
                snapshot(0, [("A", 100), ("B", 100), ("C", 100), ("D", 100)]),
            ],
            now: now
        ))
        #expect(attribution.name == nil)
        #expect(attribution.sentence == "Spread across many folders.")
    }

    @Test("One snapshot is a photograph, and has no growth in it")
    func needsTwo() {
        #expect(WeatherAttribution.of([snapshot(0, [("A", 100)])], now: now) == nil)
        #expect(WeatherAttribution.of([], now: now) == nil)
    }

    @Test("History that stopped says how far it goes")
    func staleHistory() throws {
        let attribution = try #require(WeatherAttribution.of(
            [
                snapshot(6, [("Downloads", 10)]),
                snapshot(3, [("Downloads", 10_000_000_000)]),
            ],
            now: now
        ))
        #expect(attribution.upTo != nil)
        #expect(attribution.sentence.contains("Up to "))
    }

    @Test("A folder-only scope says which folder it could see")
    func namesTheScope() throws {
        let attribution = try #require(WeatherAttribution.of(
            [
                snapshot(6, [("Downloads", 10)]),
                snapshot(0, [("Downloads", 10_000_000_000)]),
            ],
            scopeName: "Documents",
            now: now
        ))
        #expect(attribution.sentence.contains(", in Documents."))
    }

    @Test("A disk that only shrank says nothing about growth")
    func nothingGrew() {
        #expect(WeatherAttribution.of(
            [
                snapshot(6, [("Downloads", 10_000)]),
                snapshot(0, [("Downloads", 10)]),
            ],
            now: now
        ) == nil)
    }
}

@Suite("Attribution counts the disk's growth once")
struct AttributionShareTests {

    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    /// A folder and its parent both grew by the same bytes. Adding both into
    /// the denominator halves every share and reports "spread across many
    /// folders" about a disk with one obvious culprit.
    private func snapshot(_ daysAgo: Double, movies: Int64, reels: Int64) -> DirectorySnapshot {
        func folder(_ id: UInt64, parent: UInt64, name: String, size: Int64)
            -> DirectorySnapshot.Folder {
            DirectorySnapshot.Folder(
                fileID: id,
                parentFileID: parent,
                name: name,
                allocatedSize: size,
                logicalSize: size,
                descendants: 3,
                flags: Inventory.Flags.directory.rawValue
            )
        }
        return DirectorySnapshot(
            takenAt: now.addingTimeInterval(-daysAgo * 86_400),
            rootPath: "/d",
            isPartial: false,
            folders: [
                folder(1, parent: 0, name: "", size: movies + 10),
                folder(2, parent: 1, name: "Movies", size: movies),
                folder(3, parent: 2, name: "Reels", size: reels),
            ]
        )
    }

    @Test("A nested folder does not dilute its own parent's share")
    func nestedGrowthCountsOnce() throws {
        let attribution = try #require(WeatherAttribution.of(
            [
                snapshot(6, movies: 1_000, reels: 1_000),
                snapshot(0, movies: 21_000, reels: 21_000),
            ],
            now: now
        ))
        // Movies only grew because Reels did. The bytes landed in Reels, so
        // Reels is what is named — and which of the two it is cannot depend on
        // the order a dictionary happened to be in.
        #expect(attribution.name == "Reels")
        #expect(attribution.bytes == 20_000)
    }
}
