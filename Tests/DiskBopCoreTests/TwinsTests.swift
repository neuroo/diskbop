//
//  TwinsTests.swift
//  DiskBopCoreTests
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore

@Suite("Twins")
struct TwinsTests {

    private let here = VolumeIdentity(uuid: "here")
    private let there = VolumeIdentity(uuid: "there")

    private func table(_ inventory: Inventory, _ disk: VolumeIdentity, seen: Date? = nil)
        -> Twins.Table {
        Twins.Table(of: inventory, disk: disk, diskName: disk.rawValue, lastSeen: seen)
    }

    private func node(_ inventory: Inventory, _ name: String) throws -> Int {
        try #require((1..<inventory.count).first { inventory.name(of: $0) == name })
    }

    @Test("the same file on two disks is a twin; renamed or re-saved it is not")
    func matchesAreExact() throws {
        let stamp = Date(timeIntervalSince1970: 1_600_000_000)
        var one = try FixtureTree(name: "twins-one")
        var two = try FixtureTree(name: "twins-two")
        defer { one.remove(); two.remove() }

        try one.file("holiday.mov", bytes: 400_000, modified: stamp)
        try two.file("holiday.mov", bytes: 400_000, modified: stamp)
        try two.file("renamed.mov", bytes: 400_000, modified: stamp)
        try two.file("holiday-resaved.mov", bytes: 400_001, modified: stamp)

        let left = try DirectoryScanner.scan(root: one.root).get().inventory
        let right = try DirectoryScanner.scan(root: two.root).get().inventory
        let index = Twins.Index(tables: [table(left, here), table(right, there, seen: stamp)])

        let original = try node(left, "holiday.mov")
        let sightings = index.sightings(of: original, in: left, on: here)
        #expect(sightings.count == 1, "only the exact match counts")
        #expect(sightings.first?.disk == there)

        // A renamed copy and a re-saved one are different files, and DiskBop
        // says nothing about them.
        let renamed = try node(right, "renamed.mov")
        #expect(index.sightings(of: renamed, in: right, on: there).isEmpty)
        let resaved = try node(right, "holiday-resaved.mov")
        #expect(index.sightings(of: resaved, in: right, on: there).isEmpty)
    }

    @Test("the wording says what was compared, never that the files are identical")
    func wordingIsHonest() throws {
        let stamp = Date(timeIntervalSince1970: 1_600_000_000)
        var one = try FixtureTree(name: "twins-words")
        var two = try FixtureTree(name: "twins-words-2")
        defer { one.remove(); two.remove() }
        try one.file("a.mov", bytes: 1000, modified: stamp)
        try two.file("a.mov", bytes: 1000, modified: stamp)

        let left = try DirectoryScanner.scan(root: one.root).get().inventory
        let right = try DirectoryScanner.scan(root: two.root).get().inventory
        let index = Twins.Index(tables: [table(left, here), table(right, there, seen: stamp)])

        let phrase = try #require(Twins.phrase(
            for: index.sightings(of: try node(left, "a.mov"), in: left, on: here),
            on: here
        ))
        #expect(phrase.contains("same name, size and date"))
        #expect(!phrase.lowercased().contains("identical"))
        #expect(!phrase.lowercased().contains("duplicate"))
        // A disk that is not here says so, and says when it was last looked
        // at — a copy on a disk nobody can see is not a copy anybody has
        // checked, and reading quickly is exactly what somebody does on the
        // screen before they move a file.
        #expect(phrase.contains("not plugged in"))
        #expect(phrase.contains(stamp.formatted(date: .abbreviated, time: .omitted)))

        // A disk that is here says nothing about being away.
        let bothHere = Twins.Index(tables: [table(left, here), table(right, there)])
        let connected = try #require(Twins.phrase(
            for: bothHere.sightings(of: try node(left, "a.mov"), in: left, on: here),
            on: here
        ))
        #expect(!connected.contains("not plugged in"))

        // No twin means nothing is said at all. Absence is not evidence.
        #expect(Twins.phrase(for: [], on: here) == nil)
    }

    @Test("a second name for the same bytes is skipped")
    func hardLinksAreNotTwins() throws {
        var fixture = try FixtureTree(name: "twins-links")
        defer { fixture.remove() }
        try fixture.file("original.bin", bytes: 200_000)
        try fixture.hardLink("second-name.bin", to: "original.bin")

        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let duplicate = try node(inventory, "second-name.bin")
        // It is one file with two names, not two files, so it has no
        // fingerprint at all.
        #expect(Twins.fingerprint(of: duplicate, in: inventory) == nil)
    }

    @Test("a package matches as one item, and never its insides")
    func packagesMatchWhole() throws {
        let stamp = Date(timeIntervalSince1970: 1_600_000_000)
        var one = try FixtureTree(name: "twins-pkg")
        defer { one.remove() }
        try one.file("Thing.app/Contents/shared.dylib", bytes: 5000, modified: stamp)

        let inventory = try DirectoryScanner.scan(root: one.root).get().inventory
        #expect(Twins.fingerprint(of: try node(inventory, "Thing.app"), in: inventory) != nil)
        // A framework shared by two apps is not a duplicate anyone can act on.
        #expect(Twins.fingerprint(of: try node(inventory, "shared.dylib"), in: inventory) == nil)
    }

    @Test("the Elsewhere filter returns exactly the hand-computed set")
    func elsewhereFilters() throws {
        let stamp = Date(timeIntervalSince1970: 1_600_000_000)
        var one = try FixtureTree(name: "twins-filter")
        var two = try FixtureTree(name: "twins-filter-2")
        defer { one.remove(); two.remove() }
        try one.file("shared.mov", bytes: 900_000, modified: stamp)
        try one.file("mine-only.mov", bytes: 800_000, modified: stamp)
        try one.file("copies/shared-here.mov", bytes: 700_000, modified: stamp)
        try one.file("copies2/shared-here.mov", bytes: 700_000, modified: stamp)
        try two.file("shared.mov", bytes: 900_000, modified: stamp)

        let left = try DirectoryScanner.scan(root: one.root).get().inventory
        let right = try DirectoryScanner.scan(root: two.root).get().inventory
        let index = Twins.Index(tables: [table(left, here), table(right, there)])

        func names(_ rule: FileQuery.Elsewhere) -> Set<String> {
            var query = FileQuery()
            query.elsewhere = rule
            let results = InventoryQuery.run(query, on: left, twins: index, disk: here)
            return Set(results.nodes.map { left.name(of: Int($0)) })
        }

        #expect(names(.onAnotherDisk) == ["shared.mov"])
        #expect(names(.onThisDisk) == ["shared-here.mov"])
        #expect(names(.nowhereElse).contains("mine-only.mov"))
        #expect(!names(.nowhereElse).contains("shared.mov"))

        let media = MediaSet.of(left, children: ChildIndex(left))
        var query = MediaQuery()
        query.lens = .alsoElsewhere
        #expect(media.counts(in: left, twins: index, disk: here)[.alsoElsewhere] == 1)
        let matches = media.run(query, in: left, twins: index, disk: here)
        #expect(matches.items.map(\.name) == ["shared.mov"])
        let local = Twins.Index(tables: [table(left, here)])
        #expect(media.counts(in: left, twins: local, disk: here)[.alsoElsewhere] == 0)
        #expect(media.run(query, in: left, twins: local, disk: here).items.isEmpty)
    }
}

@Suite("A twin that is only in iCloud")
struct CloudTwinTests {

    /// A placeholder is a real file with a real name, size and date — it just
    /// has no bytes on this disk. It is a twin like any other, and the note
    /// that it takes no room here travels with it.
    @Test("It is still a twin, and still says it takes no room here")
    func cloudOnlyTwin() throws {
        var here = try FixtureTree(name: "twins-cloud-here")
        defer { here.remove() }
        try here.file("Holiday.mov", bytes: 4_000, modified: Date(timeIntervalSince1970: 1_600_000))

        var there = try FixtureTree(name: "twins-cloud-there")
        defer { there.remove() }
        try there.file("Holiday.mov", bytes: 4_000, modified: Date(timeIntervalSince1970: 1_600_000))

        var local = try DirectoryScanner.scan(root: here.root).get().inventory
        let remote = try DirectoryScanner.scan(root: there.root).get().inventory

        // Make the local copy a placeholder: a real logical size, no storage.
        let node = try #require((1..<local.count).first { local.name(of: $0) == "Holiday.mov" })
        local.flags[node] |= Inventory.Flags.dataless.rawValue
        local.allocatedSize[node] = 0

        let mine = VolumeIdentity(uuid: "here")
        let theirs = VolumeIdentity(uuid: "there")
        let index = Twins.Index(tables: [
            Twins.Table(of: local, disk: mine, diskName: "This Mac"),
            Twins.Table(of: remote, disk: theirs, diskName: "Studio drive"),
        ])

        // The fingerprint is name, logical size and date — storage is not part
        // of it, which is exactly why a placeholder still matches.
        #expect(index.hasTwin(node, in: local, on: mine))
        let phrase = try #require(
            Twins.phrase(for: index.sightings(of: node, in: local, on: mine), on: mine)
        )
        #expect(phrase.contains("Studio drive"))
        #expect(local.flags(of: node).contains(.dataless))
        #expect(local.allocatedSize[node] == 0)
    }

    /// One node's fingerprint is looked up in a table the bulk pass built, so
    /// if the two ever computed it differently every twin hint in the app
    /// would quietly stop appearing. They are one function now; this is what
    /// says so.
    @Test("one node's fingerprint is the one the bulk pass wrote down")
    func oneNodeMatchesTheBulkPass() throws {
        var fixture = try FixtureTree(name: "twins-one-and-all")
        defer { fixture.remove() }
        // Names either side of the eight-byte step the hash reads in, so a
        // mistake in the tail would show: 1 byte, 7, 8, 9, 16, 17.
        for name in ["a", "bcdefgh", "ijklmnop", "qrstuvwxy", "0123456789abcdef",
                     "0123456789abcdefg", "holiday.jpg", "Thing.app"] {
            try fixture.file(name, bytes: 4_096)
        }
        try fixture.file("deep/nested.bin", bytes: 8_192)

        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let bulk = Twins.fingerprints(of: inventory)

        var compared = 0
        for node in 1..<inventory.count {
            let one = Twins.fingerprint(of: node, in: inventory)
            #expect(one ?? 0 == bulk[node], "\(inventory.name(of: node))")
            if bulk[node] != 0 { compared += 1 }
        }
        #expect(compared >= 8, "the fixture has to contain fingerprinted files")
    }

    /// The table is open-addressed, so a full one would make its probe loop
    /// run forever. It cannot fill — it is made twice the size it needs — but
    /// "cannot" rests on two separate passes agreeing, so this asks what
    /// happens when they do not.
    @Test("a table with no room gives up rather than spinning")
    func aFullTableTerminates() {
        var prints = [UInt64](repeating: 0, count: 200)
        for node in 1..<200 { prints[node] = UInt64(node) &* 0x9E37_79B9_7F4A_7C15 }

        // Sized for a tenth of what it is about to be handed.
        var table = FingerprintTable(sizedFor: 16)
        let repeats = table.fill(from: prints)

        // What it did keep is right, and what it could not is simply absent —
        // a hint that is not shown, never a wrong one and never a hang.
        #expect(repeats.isEmpty)
        var found = 0
        for node in 1..<200 where table.node(for: prints[node]) != nil { found += 1 }
        #expect(found > 0)
        #expect(found < 199)
        #expect(table.node(for: 0) == nil)
    }
}
