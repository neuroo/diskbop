//
//  ReviewSelectionTests.swift
//  DiskBopKitTests
//

import Testing
import DiskBopFixtures
@testable import DiskBopCore
@testable import DiskBopKit

@MainActor
@Suite("Review selection")
struct ReviewSelectionTests {

    /// A small tree on disk, because selection is about paths and identities
    /// and both have to be real.
    private func inventory(_ build: (inout FixtureTree) throws -> Void) throws -> (Inventory, FixtureTree) {
        var fixture = try FixtureTree(name: "review")
        try build(&fixture)
        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        return (inventory, fixture)
    }

    private func node(_ inventory: Inventory, named name: String) throws -> Int32 {
        let index = try #require((1..<inventory.count).first { inventory.name(of: $0) == name })
        return Int32(index)
    }

    @Test("nothing is chosen to begin with")
    func nothingPreselected() throws {
        let (inventory, fixture) = try inventory { try $0.grow(directories: 3, filesPerDirectory: 3) }
        defer { fixture.remove() }
        let selection = ReviewSelection()
        #expect(selection.isEmpty)
        #expect(selection.totalAllocated == 0)
        #expect(!selection.contains(node: try node(inventory, named: "file-0.dat"), in: inventory))
    }

    @Test("choosing a folder replaces what was chosen inside it")
    func folderReplacesChildren() throws {
        let (inventory, fixture) = try inventory { fixture in
            try fixture.file("holiday/one.mov", bytes: 400_000)
            try fixture.file("holiday/two.mov", bytes: 300_000)
        }
        defer { fixture.remove() }

        let selection = ReviewSelection()
        selection.toggle(node: try node(inventory, named: "one.mov"), in: inventory)
        selection.toggle(node: try node(inventory, named: "two.mov"), in: inventory)
        #expect(selection.count == 2)

        let folder = try node(inventory, named: "holiday")
        selection.toggle(node: folder, in: inventory)
        // One item, and its size counted once rather than three times.
        #expect(selection.count == 1)
        #expect(selection.chosen.first?.name == "holiday")
        #expect(selection.totalAllocated == inventory.allocatedSize[Int(folder)])
    }

    @Test("choosing something already inside a chosen folder changes nothing")
    func childInsideChosenFolderIsIgnored() throws {
        let (inventory, fixture) = try inventory { fixture in
            try fixture.file("holiday/one.mov", bytes: 400_000)
        }
        defer { fixture.remove() }

        let selection = ReviewSelection()
        selection.toggle(node: try node(inventory, named: "holiday"), in: inventory)
        let total = selection.totalAllocated
        selection.toggle(node: try node(inventory, named: "one.mov"), in: inventory)
        #expect(selection.count == 1)
        #expect(selection.totalAllocated == total)
    }

    @Test("a file inside a package is chosen as the package")
    func packageIsTheUnit() throws {
        let (inventory, fixture) = try inventory { fixture in
            try fixture.file("Thing.app/Contents/MacOS/Thing", bytes: 200_000)
        }
        defer { fixture.remove() }

        let selection = ReviewSelection()
        selection.toggle(node: try node(inventory, named: "Thing"), in: inventory)
        #expect(selection.chosen.first?.name == "Thing.app")
        #expect(selection.chosen.first?.isPackage == true)
    }

    @Test("a row inside a package shows as chosen once it is")
    func packageRowsReflectTheirSelection() throws {
        let (inventory, fixture) = try inventory { fixture in
            try fixture.file("Photos.photoslibrary/database/index.sqlite", bytes: 60_000)
        }
        defer { fixture.remove() }

        let selection = ReviewSelection()
        let inside = try node(inventory, named: "index.sqlite")
        selection.toggle(node: inside, in: inventory)

        // Choosing it adds the library, so asking about the row has to give
        // the same answer. Asking about the file's own path instead left the
        // checkbox permanently unticked while the footer total went up — and a
        // second click quietly took the library back off.
        #expect(selection.contains(node: inside, in: inventory))
        #expect(selection.chosen.first?.name == "Photos.photoslibrary")

        selection.toggle(node: inside, in: inventory)
        #expect(!selection.contains(node: inside, in: inventory))
        #expect(selection.isEmpty)
    }

    @Test("choosing the same thing twice takes it back off the list")
    func togglingIsReversible() throws {
        let (inventory, fixture) = try inventory { try $0.file("a.bin", bytes: 1024) }
        defer { fixture.remove() }

        let selection = ReviewSelection()
        let node = try node(inventory, named: "a.bin")
        selection.toggle(node: node, in: inventory)
        #expect(selection.count == 1)
        selection.toggle(node: node, in: inventory)
        #expect(selection.isEmpty)
    }

    @Test("items the filter hides are still listed for review")
    func hiddenSelectionsAreDisclosed() throws {
        let (inventory, fixture) = try inventory { fixture in
            try fixture.file("big.mov", bytes: 900_000)
            try fixture.file("small.txt", bytes: 64)
        }
        defer { fixture.remove() }

        let selection = ReviewSelection()
        selection.toggle(node: try node(inventory, named: "small.txt"), in: inventory)

        var query = FileQuery()
        query.minimumBytes = 500_000
        let results = InventoryQuery.run(query, on: inventory)
        #expect(results.matchCount == 1)

        // The chosen file no longer matches, and the review screen has to say
        // so rather than move something nobody can see.
        let hidden = selection.hiddenFrom(results, in: inventory)
        #expect(hidden.count == 1)
        #expect(hidden.first?.name == "small.txt")
    }
}
