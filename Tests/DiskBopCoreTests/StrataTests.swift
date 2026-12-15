//
//  StrataTests.swift
//  DiskBopCoreTests
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore

@Suite("Strata")
struct StrataTests {

    private func date(year: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: year, month: 6, day: 15)) ?? Date()
    }

    @Test("the bands add up to the files in scope")
    func bandsSumToTheWhole() throws {
        var fixture = try FixtureTree(name: "strata-sum")
        defer { fixture.remove() }
        try fixture.file("a.bin", bytes: 200_000, modified: date(year: 2019))
        try fixture.file("b.bin", bytes: 300_000, modified: date(year: 2019))
        try fixture.file("deep/c.bin", bytes: 400_000, modified: date(year: 2024))

        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let strata = Strata.of(inventory)

        #expect(strata.total == fixture.allocatedBytes())
        #expect(strata.bands.reduce(0) { $0 + $1.allocated } == strata.total)
        // Newest year first.
        #expect(strata.bands.first?.year == 2024)
        #expect(strata.bands.last?.year == 2019)
        #expect(strata.bands.first(where: { $0.year == 2019 })?.items == 2)
    }

    @Test("a folder's date never counts, or every byte would count twice")
    func foldersAreNotCounted() throws {
        var fixture = try FixtureTree(name: "strata-folders")
        defer { fixture.remove() }
        try fixture.file("one/two/file.bin", bytes: 500_000, modified: date(year: 2020))

        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let strata = Strata.of(inventory)
        #expect(strata.bands.count == 1)
        #expect(strata.bands.first?.items == 1)
        #expect(strata.total == fixture.allocatedBytes())
    }

    @Test("a date nobody knows is its own band, never folded into a year")
    func unknownDatesStandAlone() throws {
        var fixture = try FixtureTree(name: "strata-unknown")
        defer { fixture.remove() }
        try fixture.file("dated.bin", bytes: 100_000, modified: date(year: 2021))
        let undated = try fixture.file("undated.bin", bytes: 100_000)
        var times = [timeval(tv_sec: 0, tv_usec: 0), timeval(tv_sec: 0, tv_usec: 0)]
        #expect(utimes(undated.path(percentEncoded: false), &times) == 0)

        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let strata = Strata.of(inventory)

        #expect(strata.bands.count == 2)
        // Always last, and always labelled for what it is.
        #expect(strata.bands.last?.year == nil)
        #expect(strata.bands.last?.label == "Unknown date")
        #expect(strata.bands.last?.items == 1)
    }

    @Test("a package is one item with one date")
    func packagesCountOnce() throws {
        var fixture = try FixtureTree(name: "strata-package")
        defer { fixture.remove() }
        try fixture.file("Thing.app/Contents/one.bin", bytes: 200_000, modified: date(year: 2022))
        try fixture.file("Thing.app/Contents/two.bin", bytes: 300_000, modified: date(year: 2022))

        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let strata = Strata.of(inventory)
        #expect(strata.bands.count == 1)
        #expect(strata.bands.first?.items == 1, "the app is one item, not two files")
        #expect(strata.total == fixture.allocatedBytes())
    }

    @Test("strata follow the folder being browsed")
    func strataAreScoped() throws {
        var fixture = try FixtureTree(name: "strata-scope")
        defer { fixture.remove() }
        try fixture.file("Keep/in.bin", bytes: 400_000, modified: date(year: 2023))
        try fixture.file("Other/out.bin", bytes: 900_000, modified: date(year: 2018))

        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let keep = try #require((1..<inventory.count).first { inventory.name(of: $0) == "Keep" })
        let strata = Strata.of(inventory, under: Int32(keep))

        #expect(strata.bands.count == 1)
        #expect(strata.bands.first?.year == 2023)
    }

    @Test("a year filter lists exactly that year")
    func theYearFilterMatchesTheBand() throws {
        var fixture = try FixtureTree(name: "strata-filter")
        defer { fixture.remove() }
        try fixture.file("old.bin", bytes: 100_000, modified: date(year: 2019))
        try fixture.file("new.bin", bytes: 100_000, modified: date(year: 2024))

        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let calendar = Calendar.current
        var query = FileQuery()
        query.age = .between(
            from: try #require(calendar.date(from: DateComponents(year: 2019, month: 1, day: 1))),
            to: try #require(calendar.date(from: DateComponents(year: 2020, month: 1, day: 1)))
        )
        let results = InventoryQuery.run(query, on: inventory)
        #expect(results.matchCount == 1)
        #expect(inventory.name(of: Int(try #require(results.nodes.first))) == "old.bin")
    }

    /// The linear pass and the walk must count the same bytes into the same
    /// years, or the shortcut is a wrong answer given quickly.
    ///
    /// They leave a package's contents out by different means — the walk never
    /// descends into one, the linear pass recognises the `insidePackage` flag
    /// those entries carry — so this is where a change to either would show.
    /// Everything awkward is in the tree on purpose: a package, a symlink, a
    /// second name for shared bytes, a file whose date nobody knows, and a
    /// folder that was deleted after the index was built.
    @Test("the linear pass and the walk count the same disk")
    func bothPassesAgree() throws {
        var fixture = try FixtureTree(name: "strata-agree")
        defer { fixture.remove() }
        try fixture.file("a.bin", bytes: 200_000, modified: date(year: 2019))
        try fixture.file("deep/b.bin", bytes: 300_000, modified: date(year: 2024))
        try fixture.file("deep/deeper/c.bin", bytes: 90_000, modified: date(year: 2001))
        try fixture.file("Thing.app/Contents/big.bin", bytes: 500_000, modified: date(year: 2022))
        try fixture.file("Thing.app/Contents/small.bin", bytes: 4_000, modified: date(year: 2023))
        try fixture.file("shared.bin", bytes: 120_000, modified: date(year: 2020))
        try fixture.hardLink("second-name.bin", to: "shared.bin")
        try FileManager.default.createSymbolicLink(
            at: fixture.root.appending(path: "pointer.bin"),
            withDestinationURL: fixture.root.appending(path: "a.bin")
        )

        var inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory

        // A tombstone, which only exists after a refresh — neither pass may
        // count what is no longer there.
        try FileManager.default.removeItem(at: fixture.root.appending(path: "deep/deeper"))
        let deep = fixture.root.appending(path: "deep").path(percentEncoded: false)
        _ = InventoryRefresh.apply(dirtyPaths: [deep], to: &inventory)

        let linear = Strata.of(inventory)
        let walked = Strata.of(
            inventory, under: 0, children: nil, calendar: .current, alwaysWalking: true
        )

        #expect(linear.total == walked.total)
        #expect(linear.cloudOnlyItems == walked.cloudOnlyItems)
        #expect(linear.isPartial == walked.isPartial)
        #expect(linear.bands.count == walked.bands.count)
        for (fast, slow) in zip(linear.bands, walked.bands) {
            #expect(fast.year == slow.year)
            #expect(fast.allocated == slow.allocated, "\(fast.label)")
            #expect(fast.items == slow.items, "\(fast.label)")
        }

        // And the tree really did contain the awkward cases, or this test
        // would be agreeing about nothing.
        // The package is one item, dated by the newest thing inside it, and
        // carrying everything inside it — not two files in two years.
        let bundle = try #require(walked.bands.first { $0.year == 2023 })
        #expect(bundle.items == 1)
        #expect(bundle.allocated >= 504_000)
        #expect(!walked.bands.contains { $0.year == 2022 }, "counted as the package, not as itself")
        #expect(!walked.bands.contains { $0.year == 2001 }, "the removed folder is gone")
    }

    /// Same reasoning as the allowances: a walk stopped at `maximumEntries`
    /// ends the tree where it got to, so every band is a floor. Nothing was
    /// refused, so nothing is marked unreadable, and the old test for partial
    /// coverage would have said the bands were complete.
    @Test("the bands are a floor when the scan stopped at the limit")
    func stoppingEarlyMakesTheBandsAFloor() throws {
        var fixture = try FixtureTree(name: "strata-limit")
        defer { fixture.remove() }
        try fixture.grow(directories: 10, filesPerDirectory: 20, bytes: 64)

        let whole = try DirectoryScanner.scan(root: fixture.root).get().inventory
        #expect(!Strata.of(whole).isPartial)

        let options = ScanOptions(workerCount: 2, maximumEntries: 50)
        let cut = try DirectoryScanner.scan(root: fixture.root, options: options).get().inventory
        let strata = Strata.of(cut)
        #expect(strata.isPartial)
        #expect(strata.total > 0, "it still says what it did count")
    }
}
