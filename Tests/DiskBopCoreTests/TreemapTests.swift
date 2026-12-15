//
//  TreemapTests.swift
//  DiskBopCoreTests
//
//  A treemap is a picture that makes a claim about proportion. If the areas
//  are wrong the picture lies, and nobody reading it would ever know.
//

import Testing
import DiskBopFixtures
@testable import DiskBopCore

@Suite("The treemap")
struct TreemapTests {

    private let frame = Treemap.Rectangle(left: 0, top: 0, width: 800, height: 600)

    private struct Sample {
        var fixture: FixtureTree
        let inventory: Inventory
        let children: ChildIndex
    }

    private func tree() throws -> Sample {
        var fixture = try FixtureTree(name: "treemap")
        try fixture.file("big/one.bin", bytes: 800_000)
        try fixture.file("big/two.bin", bytes: 400_000)
        try fixture.file("middle/three.bin", bytes: 300_000)
        try fixture.file("small.bin", bytes: 100_000)
        let inventory = try Scan.run(root: fixture.root).get().inventory
        return Sample(fixture: fixture, inventory: inventory, children: ChildIndex(inventory))
    }

    /// The whole of the claim: area is size. Everything else is decoration.
    @Test("a tile's area is its share of the folder")
    func areaIsSize() throws {
        let sample = try tree()
        defer { sample.fixture.remove() }
        let inventory = sample.inventory
        let children = sample.children

        let tiles = Treemap.tiles(
            of: 0, in: inventory, children: children, frame: frame, depth: 0
        )
        let total = inventory.allocatedSize[0]
        #expect(tiles.count == 3, "three things directly inside the root")

        for tile in tiles {
            let share = Double(inventory.allocatedSize[Int(tile.node)]) / Double(total)
            let area = tile.width * tile.height / frame.area
            #expect(abs(area - share) < 0.01, "\(inventory.name(of: Int(tile.node)))")
        }
    }

    /// Rows are laid across the shorter side so the tiles come out near
    /// square. A tile ten times wider than it is tall cannot be compared with
    /// its neighbours by eye and cannot be clicked.
    @Test("tiles are kept near square")
    func tilesAreSquarish() {
        let areas = (1...40).map { Double(41 - $0) * 400 }
        let laid = Treemap.squarify(areas, in: frame)
        #expect(laid.count == areas.count)

        let worst = laid.map { max($0.box.width / $0.box.height, $0.box.height / $0.box.width) }
            .max() ?? 0
        #expect(worst < 6, "worst aspect ratio was \(worst)")
    }

    @Test("the tiles fill the frame and do not overlap")
    func tilesTile() {
        let areas = [500.0, 300, 200, 120, 90, 60, 40, 25, 10, 5]
        let laid = Treemap.squarify(areas, in: frame)
        let covered = laid.reduce(0.0) { $0 + $1.box.area }
        #expect(abs(covered - frame.area) / frame.area < 0.001)

        for (index, one) in laid.enumerated() {
            #expect(one.box.left >= -0.001)
            #expect(one.box.top >= -0.001)
            #expect(one.box.left + one.box.width <= frame.width + 0.001)
            #expect(one.box.top + one.box.height <= frame.height + 0.001)
            for other in laid[(index + 1)...] where overlap(one.box, other.box) > 0.001 {
                Issue.record("tiles \(index) and \(other.index) overlap")
            }
        }
    }

    private func overlap(_ left: Treemap.Rectangle, _ right: Treemap.Rectangle) -> Double {
        let width = min(left.left + left.width, right.left + right.width) - max(left.left, right.left)
        let height = min(left.top + left.height, right.top + right.height) - max(left.top, right.top)
        return max(width, 0) * max(height, 0)
    }

    /// A folder too small to show what is inside it is drawn whole. Otherwise
    /// a three-million-file disk is three million rectangles, almost all of
    /// them under a pixel.
    @Test("a folder with no room to open is one tile")
    func smallFoldersStayWhole() throws {
        let sample = try tree()
        defer { sample.fixture.remove() }
        let inventory = sample.inventory
        let children = sample.children

        let tiles = Treemap.tiles(
            of: 0,
            in: inventory,
            children: children,
            frame: frame,
            smallest: 10_000,
            depth: 6
        )
        let allWhole = tiles.allSatisfy(\.isLeaf)
        #expect(allWhole, "nothing had room to open")
        #expect(tiles.count == 3)
    }

    @Test("and one with room shows its contents")
    func bigFoldersOpen() throws {
        let sample = try tree()
        defer { sample.fixture.remove() }
        let inventory = sample.inventory
        let children = sample.children

        let tiles = Treemap.tiles(of: 0, in: inventory, children: children, frame: frame)
        let names = Set(tiles.map { inventory.name(of: Int($0.node)) })
        #expect(names.contains("one.bin"), "the biggest file should be drawn")
        #expect(tiles.contains { $0.depth == 1 })
    }

    @Test("an empty folder draws nothing rather than crashing")
    func emptyDrawsNothing() throws {
        var fixture = try FixtureTree(name: "treemap-empty")
        defer { fixture.remove() }
        try fixture.file("only.bin", bytes: 4_096)
        let inventory = try Scan.run(root: fixture.root).get().inventory
        let children = ChildIndex(inventory)

        let leaf = try #require((1..<inventory.count).first { !inventory.isDirectory($0) })
        let ofAFile = Treemap.tiles(
            of: Int32(leaf), in: inventory, children: children, frame: frame
        )
        #expect(ofAFile.isEmpty)
        let inNoRoom = Treemap.tiles(
            of: 0,
            in: inventory,
            children: children,
            frame: Treemap.Rectangle(left: 0, top: 0, width: 0, height: 0)
        )
        #expect(inNoRoom.isEmpty)
    }

    @Test("The remainder preserves visible bytes and area in a wide directory")
    func remainder() throws {
        var index = ThroughputTests.syntheticInventory(entries: 50_000)
        for node in 1..<index.count { index.allocatedSize[node] = 100 }
        index.allocatedSize[1] = 4_999_800
        index.allocatedSize[2] = 7_000_000
        index.flags[2] |= Inventory.Flags.hidden.rawValue
        let tiles = Treemap.tiles(of: 0, in: index, children: ChildIndex(index), frame: frame)
        #expect(tiles.count <= 2_049)
        #expect(tiles.reduce(Int64(0)) { $0 + $1.bytes } == 9_999_600)
        #expect(tiles.reduce(0) { $0 + max($1.grouped, 1) } == 49_999)
        #expect(tiles.contains { $0.grouped > 0 && $0.node == 0 })
        let first = try #require(tiles.first { $0.node == 1 })
        #expect(abs(first.width * first.height / frame.area - 0.5) < 0.00001)
        let wrong = ThroughputTests.syntheticInventory(entries: 30)
        #expect(Treemap.tiles(of: 0, in: index, children: ChildIndex(wrong), frame: frame).isEmpty)
    }
}
