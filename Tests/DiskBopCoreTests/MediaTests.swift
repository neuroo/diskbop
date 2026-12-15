//
//  MediaTests.swift
//  DiskBopCoreTests
//

import Foundation
import Testing
@testable import DiskBopCore
import DiskBopFixtures

@Suite("Media")
struct MediaTests {

    /// A fixture with the shapes the lenses have to tell apart: a burst, a
    /// same-shot group, a screenshot named in French, a cloud-only item, and
    /// items Spotlight knows nothing about.
    private struct Sample {
        var fixture: FixtureTree
        var inventory: Inventory
        var children: ChildIndex
        var table: MediaTable
        var set: MediaSet
    }

    private func stamp(_ text: String) -> Int32 {
        let formatter = DateFormatter()
        // POSIX, or a formatter in the developer's own locale quietly refuses
        // to parse this and every date becomes "now".
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        formatter.timeZone = .current
        let date = formatter.date(from: text) ?? Date()
        return Int32(date.timeIntervalSinceReferenceDate)
    }

    private func sample() throws -> Sample {
        var fixture = try FixtureTree(name: "media")
        try fixture.file("Trip/IMG_0001.HEIC", bytes: 4_000_000)
        try fixture.file("Trip/IMG_0002.HEIC", bytes: 4_000_000)
        try fixture.file("Trip/IMG_0003.HEIC", bytes: 4_000_000)
        try fixture.file("Trip/IMG_0004.HEIC", bytes: 4_000_000)
        try fixture.file("Trip/IMG_0005.HEIC", bytes: 4_000_000)
        try fixture.file("Trip/clip.mov", bytes: 40_000_000)
        try fixture.file("Later/IMG_9000.HEIC", bytes: 3_000_000)
        try fixture.file("Later/IMG_9000.jpg", bytes: 1_000_000)
        try fixture.file("Later/IMG_9000 (1).jpg", bytes: 1_000_000)
        try fixture.file("Later/Capture d'écran 2024-03-02.png", bytes: 500_000)
        try fixture.file("Later/notes.txt", bytes: 100)

        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let children = ChildIndex(inventory)
        var table = MediaTable()
        let camera = table.intern("iPhone 12")

        // The trip: five shots in a burst, one video a day later.
        let names = [
            "IMG_0001.HEIC": "2019-08-03 10:00:00",
            "IMG_0002.HEIC": "2019-08-03 10:00:01",
            "IMG_0003.HEIC": "2019-08-03 10:00:03",
            "IMG_0004.HEIC": "2019-08-03 10:00:05",
            "IMG_0005.HEIC": "2019-08-03 10:00:07",
            "clip.mov": "2019-08-06 09:00:00",
        ]
        for node in 1..<inventory.count {
            let name = inventory.name(of: node)
            guard let taken = names[name] else { continue }
            var entry = MediaTable.Entry()
            entry.taken = stamp(taken)
            entry.camera = camera
            entry.modified = inventory.modified[node]
            entry.lastOpened = stamp("2020-01-01 12:00:00")
            table.set(entry, for: inventory.fileID[node])
        }

        let set = MediaSet.of(inventory, children: children, table: table)
        return Sample(
            fixture: fixture,
            inventory: inventory,
            children: children,
            table: table,
            set: set
        )
    }

    @Test("Only photos and videos are in, and a text file never is")
    func whatCounts() throws {
        let sample = try self.sample()
        defer { sample.fixture.remove() }
        #expect(sample.set.items.count == 10)
        #expect(!sample.set.items.contains { $0.name == "notes.txt" })
        #expect(sample.set.videoCount == 1)
        #expect(sample.set.photoCount == 9)
    }

    @Test("A burst is shots three seconds apart on one camera")
    func bursts() throws {
        let sample = try self.sample()
        defer { sample.fixture.remove() }
        let stacks = MediaGrouping.bursts(in: sample.set)
        #expect(stacks.count == 1)
        #expect(stacks.first?.count == 5)
        // The video the next day is a different day, let alone a different
        // burst.
        let names = stacks.first?.members.map { sample.inventory.name(of: Int($0)) } ?? []
        #expect(!names.contains("clip.mov"))
    }

    @Test("Same shot groups by name, copies and extensions alike")
    func sameShot() throws {
        let sample = try self.sample()
        defer { sample.fixture.remove() }
        let stacks = MediaGrouping.sameShot(in: sample.set)
        let group = try #require(stacks.first)
        #expect(group.count == 3)
        #expect(MediaGrouping.baseName(of: "IMG_9000 (1).jpg") == "img_9000")
        #expect(MediaGrouping.baseName(of: "IMG_9000 copy 2.jpg") == "img_9000")
    }

    @Test("A screenshot named in French is a screenshot")
    func screenshots() throws {
        let sample = try self.sample()
        defer { sample.fixture.remove() }
        var query = MediaQuery()
        query.lens = .screenshots
        let results = sample.set.run(query, in: sample.inventory)
        #expect(results.items.count == 1)
        #expect(results.items.first?.name.hasPrefix("Capture") == true)
        #expect(MediaGrouping.looksLikeScreenCapture("Screenshot 2024-01-01 at 10.00.png"))
        #expect(MediaGrouping.looksLikeScreenCapture("Bildschirmfoto 2024.png"))
        #expect(!MediaGrouping.looksLikeScreenCapture("IMG_0001.HEIC"))
    }

    @Test("No open record is its own answer, and never reads as never")
    func openRecords() throws {
        let sample = try self.sample()
        defer { sample.fixture.remove() }
        var query = MediaQuery()
        query.lens = .noOpenRecord
        let none = sample.set.run(query, in: sample.inventory)
        // The four with no Spotlight row at all.
        #expect(none.items.count == 4)
        #expect(MediaLens.noOpenRecord.note?.contains("not the same as never") == true)

        query.lens = .notOpenedInAYear
        let stale = sample.set.run(query, in: sample.inventory)
        #expect(stale.items.count == 6)
        #expect(stale.items.allSatisfy { $0.entry?.hasOpenRecord == true })
    }

    @Test("Events split at a gap of more than a day")
    func events() throws {
        let sample = try self.sample()
        defer { sample.fixture.remove() }
        let events = MediaEvents.of(sample.set, in: sample.inventory, table: sample.table)

        // The burst of five is a run; the video is one item, so it falls into
        // its month; the four with no date taken group by folder.
        let runs = events.filter { $0.grouping == .run }
        #expect(runs.count == 1)
        #expect(runs.first?.count == 5)
        #expect(runs.first?.camera == "iPhone 12")
        #expect(runs.first?.folder?.hasSuffix("Trip") == true)
        #expect(events.contains { $0.grouping == .month })
        #expect(events.contains {
            if case .folder = $0.grouping { return true }
            return false
        })
    }

    @Test("Months are bytes, and months filed by date changed are marked")
    func roll() throws {
        let sample = try self.sample()
        defer { sample.fixture.remove() }
        let roll = MediaRoll.of(sample.set)
        #expect(roll.total == sample.set.allocated)
        #expect(roll.months.reduce(0) { $0 + $1.allocated } == roll.total)
        // The four without a date taken are filed by date changed, which is
        // today, and that month is hatched.
        #expect(roll.months.last?.isHatched == true)
        #expect(roll.months.first?.isHatched == false)
    }

    @Test("A table survives being written and read back")
    func tableRoundTrip() throws {
        let sample = try self.sample()
        defer { sample.fixture.remove() }
        let read = try #require(MediaTable(decoding: sample.table.encoded()))
        #expect(read.count == sample.table.count)
        #expect(read.strings == sample.table.strings)
        for (id, entry) in sample.table.entries {
            #expect(read[id] == entry)
        }
    }

    @Test("A re-saved photo invalidates its own row")
    func invalidation() throws {
        let sample = try self.sample()
        defer { sample.fixture.remove() }
        let node = try #require((1..<sample.inventory.count).first {
            sample.inventory.name(of: $0) == "IMG_0001.HEIC"
        })
        let id = sample.inventory.fileID[node]
        #expect(sample.table.isCurrent(id, modified: sample.inventory.modified[node]))
        #expect(!sample.table.isCurrent(id, modified: sample.inventory.modified[node] + 1))

        // And the set drops the entry rather than showing a date taken from a
        // picture that is no longer there.
        var changed = sample.inventory
        changed.modified[node] += 1
        let set = MediaSet.of(changed, children: sample.children, table: sample.table)
        let item = try #require(set.items.first { $0.fileID == id })
        #expect(item.entry == nil)
        #expect(sample.table.stale(against: changed).contains(id))
    }
}

@Suite("Events under a lens")
struct NarrowedEventTests {

    @Test("An event narrowed by a lens says how big it really is")
    func saysTheWholeCount() throws {
        var fixture = try FixtureTree(name: "narrowed")
        defer { fixture.remove() }
        for index in 0..<8 {
            try fixture.file("Trip/IMG_\(index).HEIC", bytes: 4_000)
        }
        try fixture.file("Trip/clip.mov", bytes: 40_000)

        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let children = ChildIndex(inventory)
        var table = MediaTable()
        let base = Int32(Date(timeIntervalSinceReferenceDate: 700_000_000).timeIntervalSinceReferenceDate)
        for node in 1..<inventory.count {
            let kind = inventory.fileKind(of: node)
            guard kind == .image || kind == .video else { continue }
            var entry = MediaTable.Entry()
            entry.taken = base + Int32(node) * 60
            entry.modified = inventory.modified[node]
            table.set(entry, for: inventory.fileID[node])
        }

        let set = MediaSet.of(inventory, children: children, table: table)
        let whole = MediaEvents.of(set, in: inventory, table: table)
        #expect(whole.first?.count == 9)

        var query = MediaQuery()
        query.lens = .videos
        let kept = Set(set.run(query, in: inventory).items.map(\.node))
        let narrowed = whole.compactMap { $0.narrowed(to: kept, in: inventory) }
        let event = try #require(narrowed.first)
        #expect(event.count == 1)
        #expect(event.ofTotal == 9)
        #expect(event.subtitle.hasPrefix("1 of 9 · 1 video · "))
        #expect(event.photos == 0 && event.videos == 1)
        let clip = try #require(kept.first)
        #expect(event.allocated == inventory.allocatedSize[Int(clip)])
        #expect(whole.first?.photos == 8)
    }
}

@Suite("Counting what each lens holds")
struct LensCountTests {

    /// The chips' counts are worked out in one pass rather than by running
    /// twelve lenses, so the one thing worth proving is that the short way
    /// agrees with the long way — on every lens, item for item.
    @Test("One pass agrees with running every lens")
    func agreesWithRunningThem() throws {
        var fixture = try FixtureTree(name: "lens-counts")
        defer { fixture.remove() }
        try fixture.file("Trip/IMG_01.HEIC", bytes: 4_000)
        try fixture.file("Trip/IMG_02.HEIC", bytes: 4_000)
        try fixture.file("Trip/IMG_03.HEIC", bytes: 4_000)
        try fixture.file("Trip/clip.mov", bytes: 40_000)
        try fixture.file("Trip/Screenshot 2024.png", bytes: 1_000)
        try fixture.file("Trip/IMG_01.jpg", bytes: 2_000)
        try fixture.file("Trip/notes.txt", bytes: 10)

        var inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let children = ChildIndex(inventory)
        var table = MediaTable()
        let camera = table.intern("iPhone 12")
        let base = Int32(800_000_000)

        // A burst of three, a video nobody has opened, and one cloud-only
        // placeholder, so every lens has something to say.
        var shot = 0
        for node in 1..<inventory.count {
            let name = inventory.name(of: node)
            guard inventory.fileKind(of: node) == .image
                || inventory.fileKind(of: node) == .video else { continue }
            var entry = MediaTable.Entry()
            entry.camera = camera
            entry.modified = inventory.modified[node]
            if name.hasPrefix("IMG_0") {
                entry.taken = base + Int32(shot)
                shot += 1
            }
            if name == "clip.mov" { entry.lastOpened = base - 400 * 86_400 }
            if name.hasPrefix("Screenshot") { entry.source = [.screenCapture] }
            table.set(entry, for: inventory.fileID[node])
        }
        let cloud = try #require((1..<inventory.count).first {
            inventory.name(of: $0) == "clip.mov"
        })
        inventory.flags[cloud] |= Inventory.Flags.dataless.rawValue

        let set = MediaSet.of(inventory, children: children, table: table)
        let counted = set.counts(in: inventory)

        for lens in MediaLens.allCases {
            var query = MediaQuery()
            query.lens = lens
            let run = set.run(query, in: inventory).items.count
            #expect(counted[lens] == run, "\(lens.label): counted \(counted[lens] ?? -1), ran \(run)")
        }
        // And the fixture really does exercise them, rather than agreeing on
        // a row of zeroes.
        #expect(counted[.bursts] ?? 0 >= 3)
        #expect(counted[.screenshots] == 1)
        #expect(counted[.onlyInCloud] == 1)
        #expect(counted[.notOpenedInAYear] == 1)
    }
}

@Suite("Names folded to a key")
struct BaseKeyTests {

    /// The fast key and the readable name have to agree about what belongs
    /// together, or the lens and the words under it would be describing
    /// different groups.
    @Test("The key groups exactly what the name does")
    func agreesWithBaseName() {
        let names = [
            "IMG_1234.HEIC", "IMG_1234.jpg", "IMG_1234 (1).jpg", "IMG_1234 (12).png",
            "img_1234.jpeg", "IMG_1234 copy.jpg", "IMG_1234 copy 2.jpg", "IMG_1234  .jpg",
            "IMG_9999.HEIC", "Reel 04 — master.mov", "Reel 04 — master copy.mov",
            ".hidden", "no-extension", "Capture d'écran.png",
        ]
        for left in names {
            for right in names {
                let sameName = MediaGrouping.baseName(of: left) == MediaGrouping.baseName(of: right)
                let sameKey = MediaGrouping.baseKey(of: left) == MediaGrouping.baseKey(of: right)
                #expect(sameName == sameKey, "\(left) vs \(right)")
            }
        }
    }

    @Test("A copy and its original land together, however they were named")
    func copiesGroup() {
        let original = MediaGrouping.baseKey(of: "IMG_1234.HEIC")
        #expect(MediaGrouping.baseKey(of: "IMG_1234 (2).jpg") == original)
        #expect(MediaGrouping.baseKey(of: "img_1234 copy.png") == original)
        #expect(MediaGrouping.baseKey(of: "IMG_1234 copy 3.png") == original)
        #expect(MediaGrouping.baseKey(of: "IMG_1235.HEIC") != original)
    }
}

@Suite("Narrowing an event")
struct NarrowingTests {

    private func event(_ nodes: [Int32]) -> MediaEvents.Event {
        MediaEvents.Event(
            id: "e",
            grouping: .run,
            from: Date(timeIntervalSinceReferenceDate: 0),
            to: Date(timeIntervalSinceReferenceDate: 100),
            nodes: nodes,
            photos: nodes.count,
            videos: 0,
            allocated: 100,
            camera: nil,
            folder: nil
        )
    }

    @Test("It keeps the order it had, and says how big it was")
    func keepsOrderAndTotal() throws {
        let whole = event([5, 3, 9, 1])
        let narrowed = try #require(whole.narrowed(to: [9, 3]))
        #expect(narrowed.nodes == [3, 9])
        #expect(narrowed.ofTotal == 4)
        #expect(narrowed.count == 2)
    }

    @Test("An event with nothing left is not shown at all")
    func emptyDisappears() {
        #expect(event([1, 2]).narrowed(to: []) == nil)
        #expect(event([1, 2]).narrowed(to: [7]) == nil)
    }

    @Test("Nothing narrowed is the event itself, with no count to explain")
    func untouched() throws {
        let whole = event([1, 2, 3])
        let narrowed = try #require(whole.narrowed(to: [1, 2, 3]))
        #expect(narrowed.nodes == whole.nodes)
        #expect(narrowed.ofTotal == 3)
        #expect(narrowed.subtitle.hasPrefix("3 photos"))
    }
}
