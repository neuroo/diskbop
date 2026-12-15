//
//  SpaceViewTests.swift
//  DiskBopKitTests
//
//  What the Space screen has to keep true: the columns are the trail, opening
//  a folder follows the weight down, and a file that went to the Trash leaves
//  the screen.
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore
@testable import DiskBopKit

@MainActor
@Suite("The Space screen", .serialized)
struct SpaceViewTests {

    init() { ModelFixtures.useScratchHome() }

    private func showing(_ fixture: FixtureTree) async -> (model: AppModel, disk: Disk) {
        let model = AppModel(settings: .temporary())
        let disk = ModelFixtures.mountedDisk(at: fixture.root, name: "Space")
        model.adopt([disk])
        await model.scan(disk)
        model.select(.disk(disk.identity))
        return (model, disk)
    }

    /// Built the way the screen builds it, key and all — so a test of what is
    /// on screen is also a test of what makes the screen build it again.
    private func board(_ model: AppModel, _ disk: Disk) throws -> SpaceBoard {
        let inventory = try #require(disk.inventory)
        var query = FileQuery()
        query.minimumVisibleBytes = model.settings.minimumVisibleBytes
        query.includeHidden = model.settings.showsHiddenFiles
        return SpaceBoard.of(
            trail: model.trail,
            in: inventory,
            children: model.childIndex(for: disk),
            query: query,
            key: "\(inventory.generation)-"
                + "\(disk.filesUpdatedAt?.timeIntervalSinceReferenceDate ?? 0)-"
                + "\(model.query.scope)-"
                + "\(model.settings.minimumVisibleBytes)-\(model.settings.showsHiddenFiles)"
        )
    }

    private func columns(_ model: AppModel, _ disk: Disk) throws -> [SpaceColumn] {
        try board(model, disk).columns
    }

    @Test("overview matches the first five root items, including visibility and size settings")
    func overviewItems() throws {
        var tree = SampleDisks.inventory()
        let children = ChildIndex(tree)
        let roots = Array(children.children(of: 0))
        #expect(roots.count > 5)
        let first = try #require(roots.first)
        tree.flags[Int(first)] |= Inventory.Flags.hidden.rawValue
        let last = try #require(roots.last)
        tree.flags[Int(last)] |= Inventory.Flags.removed.rawValue
        for hidden in [false, true] {
            for floor: Int64 in [0, 1 << 30, 20 << 30] {
                var query = FileQuery()
                query.minimumVisibleBytes = floor
                query.includeHidden = hidden
                let full = InventoryQuery.browse(0, in: tree, children: children, query: query)
                #expect(OverviewItems.largest(tree, children, query) == Array(full.nodes.prefix(5)))
            }
        }
        let other = SampleDisks.inventory()
        #expect(OverviewItems.largest(other, children, FileQuery()).isEmpty)
    }

    @Test("a disk opens on the screen that answers what is taking the room")
    func spaceIsWhereADiskOpens() async throws {
        var fixture = try FixtureTree(name: "space-landing")
        defer { fixture.remove() }
        try fixture.file("a/one.bin", bytes: 4_096)
        let (model, _) = await showing(fixture)
        #expect(model.tab == .space)
    }

    @Test("the columns are the trail, and each one shows the way on")
    func columnsFollowTheTrail() async throws {
        var fixture = try FixtureTree(name: "space-columns")
        defer { fixture.remove() }
        try fixture.file("Work/Project/big.bin", bytes: 9_000_000)
        try fixture.file("Spare/small.bin", bytes: 800_000)
        let (model, disk) = await showing(fixture)
        let inventory = try #require(disk.inventory)

        let project = try #require(
            (1..<inventory.count).first { inventory.name(of: $0) == "Project" }
        )
        model.open(folder: Int32(project))

        let columns = try columns(model, disk)
        #expect(columns.map(\.name) == [inventory.root.lastPathComponent, "Work", "Project"])
        // Every column but the last points at the one after it, which is what
        // makes the trail readable rather than three unrelated lists.
        #expect(columns[0].opened == columns[1].folder)
        #expect(columns[1].opened == columns[2].folder)
        #expect(columns[2].opened == nil)
    }

    @Test("Unscanned folders remain visible and are never described as empty")
    func incompleteFolder() throws {
        var fixture = try FixtureTree(name: "partial-space")
        defer { fixture.remove() }
        try fixture.file("Work/project", bytes: 42)
        var inventory = try DirectoryScanner.scan(
            root: fixture.root, options: ScanOptions(maximumEntries: 2)
        ).get().inventory
        let children = ChildIndex(inventory)
        var query = FileQuery()
        query.minimumVisibleBytes = 512_000
        func rows() -> [SpaceRow] {
            SpaceColumns.of(trail: [0], in: inventory, children: children, query: query).first?.rows ?? []
        }
        let folder = try #require(rows().first)
        #expect(folder.name == "Work" && folder.detail == "Size unknown")
        #expect(folder.size == "—")
        inventory.flags[0] &= ~Inventory.Flags.stoppedEarly.rawValue
        inventory.markUnreadable(Int(folder.node), errorCode: EACCES)
        let skipped = try #require(rows().first)
        #expect(skipped.size == "—" && skipped.detail == "Couldn’t read")
        query.minimumBytes = 100
        #expect(rows().isEmpty)

        let disk = ModelFixtures.mountedDisk(at: fixture.root)
        disk.inventory = inventory
        let model = AppModel(settings: .temporary())
        ModelFixtures.showing(disk, in: model)
        defer { model.stop() }
        var offered: URL?
        model.accessPicker = { url, _, _ in offered = url; return nil }
        model.open(folder: folder.node)
        #expect(offered?.path == fixture.root.appending(path: "Work").path)
        #expect(disk.accessURL == fixture.root && model.query.scope == 0)
    }

    @Test("a column is heaviest first")
    func columnsAreSortedBySize() async throws {
        var fixture = try FixtureTree(name: "space-order")
        defer { fixture.remove() }
        // Above the 500 KiB the settings hide by default: this is about order,
        // not about the floor.
        try fixture.file("small/a.bin", bytes: 700_000)
        try fixture.file("huge/b.bin", bytes: 9_000_000)
        try fixture.file("middle/c.bin", bytes: 3_000_000)
        let (model, disk) = await showing(fixture)

        let rows = try #require(columns(model, disk).first?.rows)
        #expect(rows.map(\.name) == ["huge", "middle", "small"])
        // The top row's bar is full and the rest are read against it.
        #expect(rows[0].share == 1)
        #expect(rows[1].share < rows[0].share)
    }

    /// A column lists what you can go into. Everything else is a leaf, and the
    /// leaves are in the list beside the columns — listing both put the same
    /// files in the column and in the list, side by side, which in a folder of
    /// photos made the two identical.
    @Test("a column lists folders, and the list beside it lists files")
    func columnsHoldFoldersAndTheListHoldsFiles() async throws {
        var fixture = try FixtureTree(name: "space-division")
        defer { fixture.remove() }
        try fixture.file("Inner/deep.bin", bytes: 9_000_000)
        try fixture.file("right-here.bin", bytes: 4_000_000)
        let (model, disk) = await showing(fixture)

        let shown = try board(model, disk)
        #expect(shown.columns.last?.rows.map(\.name) == ["Inner"])
        #expect(shown.heavy.map(\.name) == ["deep.bin", "right-here.bin"])
        // And the column says what it is leaving out rather than going quiet.
        #expect(shown.columns.last?.footnote?.contains("1 file here") == true)
    }

    /// One click, one folder. It used to keep opening while one child held
    /// most of what was above it, which arrives as "I clicked a folder and it
    /// opened three".
    @Test("clicking a folder opens that folder and no others")
    func openingGoesOneLevel() async throws {
        var fixture = try FixtureTree(name: "space-corridor-app")
        defer { fixture.remove() }
        try fixture.file("Library/Developer/Xcode/DerivedData/big.a", bytes: 9_000_000)
        try fixture.file("Movies/clip.mov", bytes: 3_000_000)
        let (model, disk) = await showing(fixture)
        let inventory = try #require(disk.inventory)

        let library = try #require(
            (1..<inventory.count).first { inventory.name(of: $0) == "Library" }
        )
        model.open(folder: Int32(library))

        #expect(inventory.name(of: Int(model.query.scope)) == "Library")
        #expect(try columns(model, disk).map(\.name).suffix(2)
            == [inventory.root.lastPathComponent, "Library"])
    }

    @Test("the biggest files below are listed however deep they are")
    func biggestFilesReachDown() async throws {
        var fixture = try FixtureTree(name: "space-heavy")
        defer { fixture.remove() }
        try fixture.file("Build/a/b/c/product.bin", bytes: 7_000_000)
        try fixture.file("Build/note.txt", bytes: 900)
        let (model, disk) = await showing(fixture)
        let inventory = try #require(disk.inventory)

        let weight = SpaceTrail.heaviest(
            under: 0,
            in: inventory,
            children: model.childIndex(for: disk)
        )
        let rows = SpaceColumns.heavyRows(weight, in: inventory, under: 0)
        #expect(rows.first?.name == "product.bin")
        // Where it is, relative to where you are standing. The absolute path
        // is the same prefix on every row and would push the news off the end.
        #expect(rows.first?.location == "Build/a/b/c")
    }

    /// An index that is appended to keeps its generation, deliberately — so a
    /// screen that keys off the generation alone never notices a refresh, and
    /// a file that went to the Trash stays on screen. This screen asks the
    /// disk when its files last changed as well.
    @Test("a file that went to the Trash leaves the screen")
    func trashedFilesLeave() async throws {
        var fixture = try FixtureTree(name: "space-trash")
        defer { fixture.remove() }
        let doomed = try fixture.file("Big/huge.bin", bytes: 9_000_000)
        try fixture.file("Big/keep.bin", bytes: 4_000_000)
        let (model, disk) = await showing(fixture)
        let before = try #require(disk.inventory)
        let generation = before.generation

        let big = try #require(
            (1..<before.count).first { before.name(of: $0) == "Big" }
        )
        model.open(folder: Int32(big))
        let onScreen = try board(model, disk)
        #expect(onScreen.heavy.map(\.name) == ["huge.bin", "keep.bin"])
        let key = onScreen.key

        try FileManager.default.removeItem(at: doomed)
        var outcome = TrashOutcome()
        outcome.moved = [doomed.path(percentEncoded: false)]
        await model.absorb(outcome, for: disk)

        let after = try #require(disk.inventory)
        #expect(after.generation == generation, "a refresh appends; it does not rebuild")
        #expect(disk.filesUpdatedAt != nil, "the screen has nothing else to notice the change by")

        // The key has to have moved, or the screen is never asked to build
        // itself again and goes on showing a row for a file that is now in the
        // Trash. Nothing else about this refresh moved: same generation, same
        // folder, same settings.
        let rebuilt = try board(model, disk)
        #expect(rebuilt.key != key, "nothing would make the screen build again")
        #expect(rebuilt.heavy.map(\.name) == ["keep.bin"])
    }

    @Test("ticking a biggest file puts it in the review list and nowhere else")
    func tickingChoosesForReview() async throws {
        var fixture = try FixtureTree(name: "space-tick")
        defer { fixture.remove() }
        try fixture.file("Big/huge.bin", bytes: 9_000_000)
        let (model, disk) = await showing(fixture)
        let inventory = try #require(disk.inventory)

        let weight = SpaceTrail.heaviest(
            under: 0,
            in: inventory,
            children: model.childIndex(for: disk)
        )
        let node = try #require(weight.items.first?.node)
        model.review.toggle(node: node, in: inventory)

        #expect(model.review.count == 1)
        #expect(model.pendingTrash.isEmpty, "ticking is not asking for anything to move")
        #expect(FileManager.default.fileExists(
            atPath: inventory.path(of: Int(node))
        ), "and nothing has moved")
    }
}
