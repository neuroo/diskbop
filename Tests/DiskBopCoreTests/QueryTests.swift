//
//  QueryTests.swift
//  DiskBopCoreTests
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore

@Suite("Query")
struct QueryTests {

    /// An index built without a filesystem, so a filter can be tested against
    /// exactly the dates and sizes it is supposed to separate.
    struct SampleFile {
        var name: String
        var bytes: Int64
        var daysAgo: Int?

        init(_ name: String, _ bytes: Int64, _ daysAgo: Int?) {
            self.name = name
            self.bytes = bytes
            self.daysAgo = daysAgo
        }
    }

    static func inventory(_ files: [SampleFile]) -> Inventory {
        let storage = InventoryStorage()
        storage.appendRoot(name: "Test")
        var batch = DirectoryBatch(
            node: 0, insidePackage: false, handle: nil, nameBytes: [], entries: [], errorCode: 0
        )
        let today = Date()
        for file in files {
            let offset = UInt32(batch.nameBytes.count)
            batch.nameBytes.append(contentsOf: file.name.utf8)
            let modified = file.daysAgo.map { days -> Int32 in
                let date = Calendar.current.date(byAdding: .day, value: -days, to: today) ?? today
                return Int32(clamping: Int64(date.timeIntervalSinceReferenceDate.rounded(.down)))
            }
            batch.entries.append(ScannedEntry(
                nameOffset: offset,
                nameLength: UInt16(file.name.utf8.count),
                flags: 0,
                kind: FileKindTable.kind(forName: file.name).rawValue,
                fileID: UInt64(offset) + 1,
                logicalSize: file.bytes,
                allocatedSize: file.bytes,
                modified: modified ?? Inventory.unknownDate
            ))
        }
        _ = storage.append(batch)
        return storage.finish(root: URL(filePath: "/tmp/test"), deviceID: 1)
    }

    static let sample: [SampleFile] = [
        SampleFile("holiday.mov", 8_000_000_000, 400),
        SampleFile("archive.zip", 3_000_000_000, 800),
        SampleFile("recent-edit.mov", 5_000_000_000, 10),
        SampleFile("report.pdf", 40_000_000, 500),
        SampleFile("installer.dmg", 1_200_000_000, 100),
        SampleFile("tiny.txt", 400, 1000),
        SampleFile("undated.bin", 900_000_000, nil),
    ]

    private func names(_ results: QueryResults, _ inventory: Inventory) -> [String] {
        results.nodes.map { inventory.name(of: Int($0)) }
    }

    @Test("no filter returns everything, largest first")
    func unfilteredIsLargestFirst() {
        let inventory = Self.inventory(Self.sample)
        let results = InventoryQuery.run(FileQuery(), on: inventory)
        #expect(results.matchCount == 7)
        #expect(names(results, inventory).first == "holiday.mov")
        #expect(names(results, inventory).last == "tiny.txt")
        #expect(results.matchedAllocated == 18_140_000_400)
        #expect(!results.hasMore)
    }

    @Test("older than combines with a minimum size")
    func ageAndSizeCombine() {
        let inventory = Self.inventory(Self.sample)
        var query = FileQuery()
        query.age = .olderThan(months: 6)
        query.minimumBytes = 1_000_000_000
        let results = InventoryQuery.run(query, on: inventory)
        #expect(Set(names(results, inventory)) == ["holiday.mov", "archive.zip"])
        #expect(results.matchedAllocated == 11_000_000_000)
    }

    @Test("a file with no date is never old enough")
    func unknownDatesNeverSatisfyOlderThan() {
        let inventory = Self.inventory(Self.sample)
        var query = FileQuery()
        query.age = .olderThan(months: 1)
        let results = InventoryQuery.run(query, on: inventory)
        #expect(!names(results, inventory).contains("undated.bin"))

        query.age = .unknown
        let unknown = InventoryQuery.run(query, on: inventory)
        #expect(names(unknown, inventory) == ["undated.bin"])
    }

    @Test("before a date excludes that day itself")
    func beforeDateIsExclusive() {
        let day = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let calendar = Calendar.current
        let onTheDay = calendar.startOfDay(for: day).addingTimeInterval(3600)
        let theDayBefore = calendar.date(byAdding: .day, value: -1, to: onTheDay) ?? onTheDay

        let storage = InventoryStorage()
        storage.appendRoot(name: "Test")
        var batch = DirectoryBatch(
            node: 0, insidePackage: false, handle: nil, nameBytes: [], entries: [], errorCode: 0
        )
        for (name, date) in [("on-the-day.bin", onTheDay), ("the-day-before.bin", theDayBefore)] {
            let offset = UInt32(batch.nameBytes.count)
            batch.nameBytes.append(contentsOf: name.utf8)
            batch.entries.append(ScannedEntry(
                nameOffset: offset,
                nameLength: UInt16(name.utf8.count),
                flags: 0,
                kind: 0,
                fileID: UInt64(offset) + 1,
                logicalSize: 10,
                allocatedSize: 10,
                modified: Int32(clamping: Int64(date.timeIntervalSinceReferenceDate.rounded(.down)))
            ))
        }
        _ = storage.append(batch)
        let inventory = storage.finish(root: URL(filePath: "/tmp/test"), deviceID: 1)

        var query = FileQuery()
        query.age = .before(day)
        let results = InventoryQuery.run(query, on: inventory)
        #expect(names(results, inventory) == ["the-day-before.bin"])
    }

    @Test("kind narrows to the chosen families")
    func kindFilters() {
        let inventory = Self.inventory(Self.sample)
        var query = FileQuery()
        query.kinds = [.video]
        let videos = InventoryQuery.run(query, on: inventory)
        #expect(Set(names(videos, inventory)) == ["holiday.mov", "recent-edit.mov"])

        query.kinds = []
        #expect(InventoryQuery.run(query, on: inventory).matchCount == 0)
    }

    @Test("oldest first orders by date, and puts no-date files nowhere near the top")
    func oldestFirstOrders() {
        let inventory = Self.inventory(Self.sample)
        var query = FileQuery()
        query.sort = .oldestFirst
        let results = InventoryQuery.run(query, on: inventory)
        #expect(names(results, inventory).first == "tiny.txt")
        #expect(names(results, inventory).last == "undated.bin")
    }

    @Test("search matches part of a name, ignoring case")
    func searchMatches() {
        let inventory = Self.inventory(Self.sample + [SampleFile("Café Réunion.mov", 10, 5)])
        var query = FileQuery()
        query.searchText = "HOLI"
        #expect(names(InventoryQuery.run(query, on: inventory), inventory) == ["holiday.mov"])

        query.searchText = "réunion"
        #expect(names(InventoryQuery.run(query, on: inventory), inventory) == ["Café Réunion.mov"])

        query.searchText = "nothing here"
        #expect(InventoryQuery.run(query, on: inventory).matchCount == 0)
    }

    @Test("a limit reports that there is more, and still returns the best")
    func limitReportsMore() {
        let inventory = Self.inventory(Self.sample)
        let results = InventoryQuery.run(FileQuery(), on: inventory, limit: 2)
        #expect(results.hasMore)
        #expect(results.matchCount == 7)
        #expect(names(results, inventory) == ["holiday.mov", "recent-edit.mov"])
        // The totals describe everything that matched, not the two shown.
        #expect(results.matchedAllocated == 18_140_000_400)
    }

    // MARK: - Browsing

    private func browsed(_ inventory: Inventory, _ folder: Int32, _ query: FileQuery = FileQuery())
        -> [String] {
        let results = InventoryQuery.browse(
            folder, in: inventory, children: ChildIndex(inventory), query: query
        )
        return results.nodes.map { inventory.name(of: Int($0)) }
    }

    private func node(_ inventory: Inventory, _ name: String) throws -> Int32 {
        Int32(try #require((1..<inventory.count).first { inventory.name(of: $0) == name }))
    }

    @Test("browsing shows what is directly inside a folder, largest first")
    func browseListsDirectChildren() throws {
        var fixture = try FixtureTree(name: "browse")
        defer { fixture.remove() }
        try fixture.file("Media/big.mov", bytes: 900_000)
        try fixture.file("Media/small.txt", bytes: 100)
        try fixture.file("Media/Selects/one.mov", bytes: 400_000)
        try fixture.file("Docs/notes.pdf", bytes: 5000)

        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        #expect(browsed(inventory, 0) == ["Media", "Docs"])

        // Only what is *in* Media, not what is below it.
        let media = try node(inventory, "Media")
        #expect(browsed(inventory, media) == ["big.mov", "Selects", "small.txt"])
    }

    @Test("a folder carries the total of everything below it")
    func foldersCarryTheirSubtree() throws {
        var fixture = try FixtureTree(name: "browse-totals")
        defer { fixture.remove() }
        try fixture.file("Deep/one.bin", bytes: 400_000)
        try fixture.file("Deep/Deeper/two.bin", bytes: 300_000)

        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let deep = try node(inventory, "Deep")
        let results = InventoryQuery.browse(
            0, in: inventory, children: ChildIndex(inventory), query: FileQuery()
        )
        // The row for a folder is worth reading only if it says how much is
        // under it, not how big the folder itself is.
        #expect(results.matchedAllocated == inventory.allocatedSize[Int(deep)])
        #expect(inventory.allocatedSize[Int(deep)] == fixture.allocatedBytes())
    }

    @Test("a package is listed but never opened")
    func packagesAreLeaves() throws {
        var fixture = try FixtureTree(name: "browse-package")
        defer { fixture.remove() }
        try fixture.file("Thing.app/Contents/MacOS/Thing", bytes: 200_000)
        try fixture.file("Plain/inside.bin", bytes: 1000)

        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        #expect(browsed(inventory, 0).contains("Thing.app"))
        #expect(!InventoryQuery.isNavigable(try node(inventory, "Thing.app"), in: inventory))
        #expect(InventoryQuery.isNavigable(try node(inventory, "Plain"), in: inventory))
        // Neither is a file.
        #expect(!InventoryQuery.isNavigable(try node(inventory, "inside.bin"), in: inventory))
    }

    @Test("hidden items stay hidden until asked for")
    func browseRespectsHidden() throws {
        var fixture = try FixtureTree(name: "browse-hidden")
        defer { fixture.remove() }
        try fixture.file("visible.bin", bytes: 100)
        try fixture.file(".hidden.bin", bytes: 100)

        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        #expect(browsed(inventory, 0) == ["visible.bin"])

        var query = FileQuery()
        query.includeHidden = true
        #expect(Set(browsed(inventory, 0, query)) == ["visible.bin", ".hidden.bin"])
    }

    @Test("the trail leads from the root to where you are")
    func trailIsThePathBack() throws {
        var fixture = try FixtureTree(name: "browse-trail")
        defer { fixture.remove() }
        try fixture.file("one/two/three/file.bin", bytes: 10)

        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let three = try node(inventory, "three")
        let trail = InventoryQuery.trail(to: three, in: inventory)
        #expect(trail.map { inventory.name(of: Int($0)) }.dropFirst() == ["one", "two", "three"])
        #expect(trail.first == 0)
        #expect(InventoryQuery.trail(to: 0, in: inventory) == [0])
    }

    @Test("searching inside a folder stays inside it")
    func searchIsScopedToTheFolder() throws {
        var fixture = try FixtureTree(name: "browse-scoped")
        defer { fixture.remove() }
        try fixture.file("Keep/wanted.mov", bytes: 900_000)
        try fixture.file("Other/wanted.mov", bytes: 900_000)

        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        var query = FileQuery()
        query.searchText = "wanted"
        #expect(InventoryQuery.run(query, on: inventory).matchCount == 2)

        query.scope = try node(inventory, "Keep")
        let scoped = InventoryQuery.run(query, on: inventory)
        #expect(scoped.matchCount == 1)
        #expect(inventory.path(of: Int(try #require(scoped.nodes.first))).contains("/Keep/"))
    }

    @Test("a folder's age is the newest thing inside it")
    func folderAgeIsNewestChild() throws {
        var fixture = try FixtureTree(name: "folder-age")
        defer { fixture.remove() }
        try fixture.file("mixed/old.bin", bytes: 10, modified: Date(timeIntervalSince1970: 1_000_000_000))
        try fixture.file("mixed/new.bin", bytes: 10, modified: Date(timeIntervalSince1970: 1_700_000_000))

        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let folder = try #require((1..<inventory.count).first { inventory.name(of: $0) == "mixed" })
        let newest = try #require(inventory.modifiedDate(of: folder))
        #expect(abs(newest.timeIntervalSince1970 - 1_700_000_000) < 1)
    }

    /// The name search skips ahead rather than trying every offset, which is
    /// the one place in the query a clever algorithm hides. It is held against
    /// the obvious answer over every awkward shape there is: the needle at the
    /// start, at the end, spanning the whole name, overlapping itself, one
    /// byte long, longer than the name, and in the wrong case.
    ///
    /// Swift's own `contains` is the reference. If these two ever disagree,
    /// the fast one is wrong.
    @Test("skipping ahead finds exactly what looking everywhere would")
    func searchSkipsWithoutMissing() throws {
        let names = [
            "file-4242.dat", "file-1234.dat", "holiday.jpg", "aaaa.txt", "aaab.txt",
            "banana.mov", "ana.mov", "a.txt", "report-final-FINAL.pdf", "x",
            "datadatadata.bin", "tada.bin", "END", "the end.txt", "endless.zip"
        ]
        let needles = [
            "file-4242", "dat", "a", "aa", "aaa", "ana", "anana", "x", "end",
            "END", "FILE", "report-final-final.pdf", "z", "this is far too long", ""
        ]

        var fixture = try FixtureTree(name: "query-search")
        defer { fixture.remove() }
        for name in names { try fixture.file(name, bytes: 8_192) }
        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory

        for text in needles {
            var query = FileQuery()
            query.searchText = text
            query.minimumBytes = 0
            let found = Set(
                InventoryQuery.run(query, on: inventory, limit: 500).nodes
                    .map { inventory.name(of: Int($0)) }
            )
            // An empty search is not a search for nothing, it is no search
            // at all — which is the one place the reference below does not
            // answer the same question the app does.
            let expected = text.isEmpty ? Set(names) : Set(
                names.filter { $0.lowercased().contains(text.lowercased()) }
            )
            #expect(found == expected, "searching for \"\(text)\"")
        }
    }
}
