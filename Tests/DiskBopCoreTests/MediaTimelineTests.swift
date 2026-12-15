//
//  MediaTimelineTests.swift
//  DiskBopCoreTests
//

import Foundation
import Testing
@testable import DiskBopCore

@Suite("Media timelines")
struct MediaTimelineTests {
    private struct Library {
        let inventory: Inventory
        let set: MediaSet
        let table: MediaTable

        var events: [MediaEvents.Event] {
            MediaEvents.of(set, in: inventory, table: table)
        }
    }

    /// Index order, size order and capture order can all differ.
    private func library(
        dates: [Int32],
        sizes: [Int64],
        cameras: [Int32] = [],
        videos: Set<Int> = [],
        calendar: Calendar = .current
    ) -> Library {
        let inventory = QueryTests.inventory(dates.indices.map { index in
            let suffix = videos.contains(index) ? "mov" : "jpg"
            return QueryTests.SampleFile("shot-\(index).\(suffix)", sizes[index], 1)
        })
        var table = MediaTable()
        _ = table.intern("Camera A")
        _ = table.intern("Camera B")
        for (index, date) in dates.enumerated() {
            let node = index + 1
            var entry = MediaTable.Entry()
            entry.taken = date
            entry.camera = cameras.isEmpty ? 0 : cameras[index]
            entry.modified = inventory.modified[node]
            table.set(entry, for: inventory.fileID[node])
        }
        let set = MediaSet.of(inventory, children: ChildIndex(inventory), table: table, calendar: calendar)
        return Library(inventory: inventory, set: set, table: table)
    }

    @Test("The saved media table preserves every field, including unaligned rows and a sliced buffer")
    func tableFields() throws {
        var table = MediaTable()
        table.gatheredAt = Date(timeIntervalSinceReferenceDate: 35)
        var item = MediaTable.Entry()
        item.taken = -18
        item.lastOpened = 101
        item.lookedAt = 102
        item.width = 3_840
        item.height = 2_160
        item.duration = 91
        item.camera = table.intern("N°1")
        item.codec = table.intern("HEVC")
        item.modified = 308
        item.source = [.header, .spotlight, .screenCapture]
        table.set(item, for: UInt64.max)
        table.set(MediaTable.Entry(), for: 7)
        let encoded = table.encoded()
        var data = Data([0x42])
        data.append(encoded)
        #expect(try #require(MediaTable(decoding: data.dropFirst())) == table)
        #expect(MediaTable(decoding: MediaTable().encoded()) == MediaTable())
    }

    @Test("Incomplete rows and impossible record counts discard the cached media table")
    func invalidTable() {
        var table = MediaTable()
        _ = table.intern("Cam")
        table.set(MediaTable.Entry(), for: 123)
        let data = table.encoded()
        for length in 0..<data.count {
            #expect(MediaTable(decoding: data.prefix(length)) == nil)
        }
        var header = MediaTable().encoded().dropLast(4)
        header.appendRaw(UInt32.max)
        #expect(MediaTable(decoding: header) == nil)
        #expect(MediaTable(decoding: data + Data([1])) == nil)
    }

    @Test("Each photo and video contributes to just one source, including screen captures")
    func sourceTotals() {
        let sample = library(
            dates: [10, 11, 12, 13, 14, 15],
            sizes: [16, 8, 4, 2, 1, 32],
            cameras: [0, 0, 1, 0, 1, -1],
            videos: [1, 4]
        )
        var table = sample.table
        for node in [4, 5] {
            let fileID = sample.inventory.fileID[node]
            var entry = table[fileID] ?? MediaTable.Entry()
            entry.source.insert(.screenCapture)
            table.set(entry, for: fileID)
        }
        let index = sample.inventory
        let set = MediaSet.of(index, children: ChildIndex(index), table: table)
        let sources = MediaSources.of(set, table: table).sources
        let names = ["No record", "Camera A", "Camera B", "Screenshots", "Screen recordings"]
        #expect(sources.map(\.name) == names)
        #expect(sources.map(\.items) == [1, 2, 1, 1, 1])
        #expect(sources.map(\.allocated) == [32, 24, 4, 2, 1])
    }

    @Test("The full span of valid capture dates splits into two bursts and two events")
    func distantDates() {
        let first = Int32.min + 1
        let last = Int32.max
        let sample = library(
            dates: [last, first + 3, last - 1, first, last - 3, first + 1],
            sizes: [100, 50, 900, 50, 600, 80]
        )
        let bursts = MediaGrouping.bursts(in: sample.set)
        #expect(bursts.map(\.members) == [[4, 6, 2], [5, 3, 1]])
        #expect(bursts.map(\.leader) == [6, 3])
        let events = sample.events
        #expect(events.map(\.grouping) == [.month, .month])
        #expect(events.map(\.nodes) == [[3, 5, 1], [6, 4, 2]])
        #expect(events.first?.to.timeIntervalSinceReferenceDate == TimeInterval(last))
        #expect(events.last?.from.timeIntervalSinceReferenceDate == TimeInterval(first))
        #expect(events.map(\.allocated) == [1600, 180])
    }

    @Test("Events keep size ties in capture order, include videos and separate missing dates")
    func tiesAndMissingDates() {
        let sample = library(
            dates: [86_400, 0, Inventory.unknownDate, 1, 0, 86_403, 172_804],
            sizes: [50, 30, 200, 50, 30, 60, 90],
            cameras: [0, 1, 1, 0, 1, 0, 0],
            videos: [3]
        )
        let events = sample.events
        #expect(events.map(\.nodes) == [[6, 4, 1, 2, 5], [7], [3]])
        #expect(events.first?.grouping == .run)
        #expect(events.first?.camera == "Camera A")
        #expect(events.first?.videos == 1)
        #expect(events.first?.photos == 4)
        #expect(events.first?.allocated == 220)
        #expect(events.first?.from.timeIntervalSinceReferenceDate == 0)
        #expect(events.first?.to.timeIntervalSinceReferenceDate == 86_403)
        #expect(events.reduce(0) { $0 + $1.allocated } == sample.set.allocated)
        #expect(MediaGrouping.bursts(in: sample.set).isEmpty)
    }

    @Test("December and January appear in consecutive years")
    func december() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        // Midnight on 1 January 2001 is the reference date.
        let sample = library(dates: [-1, 0], sizes: [10, 20], calendar: calendar)
        let roll = MediaRoll.of(sample.set, calendar: calendar)
        #expect(roll.months.map { calendar.component(.year, from: $0.start) } == [2000, 2001])
        #expect(roll.months.map { calendar.component(.month, from: $0.start) } == [12, 1])
        #expect(roll.months.map(\.allocated) == [10, 20])
        #expect(sample.events.map(\.allocated) == [20, 10])
    }

    @Test("A burst includes a three-second gap and stays on one camera")
    func burstBoundary() {
        let sample = library(
            dates: [6, 0, 3, 3, 10, 3, 3, 0],
            sizes: [100, 10, 100, 50, 40, 20, 200, 20],
            cameras: [0, 0, 0, 1, 0, 1, 0, 1],
            videos: [6]
        )
        let bursts = MediaGrouping.bursts(in: sample.set)
        #expect(bursts.map(\.members) == [[2, 3, 1], [8, 4, 6]])
        #expect(bursts.map(\.leader) == [3, 4])
    }
}
