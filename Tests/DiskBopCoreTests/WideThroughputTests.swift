//
//  WideThroughputTests.swift
//  DiskBopCoreTests
//

import Testing
@testable import DiskBopCore

extension ThroughputTests {
    @Test("opening a very wide folder and paging", .enabled(if: isEnabled))
    func wideFolder() {
        let index = Self.syntheticInventory(entries: 1_000_000)
        let children = ChildIndex(index)
        reportMachine()
        let paths = stride(from: 2_000, through: 1_000_000, by: 2_000).map { index.path(of: $0) }
        measure("resolve 500 paths among 1M", budget: 50) {
            let found = children.resolve(paths: paths, in: index)
            #expect(found.count == 500)
            #expect(found[paths[499]] == 1_000_000)
        }
        for sort in FileQuery.Sort.allCases {
            var query = FileQuery()
            query.sort = sort
            var page = QueryResults.none
            measure("browse 1M \(sort.rawValue)", budget: 16) {
                page = InventoryQuery.browse(0, in: index, children: children, query: query)
            }
            #expect(page.nodes.count == 1_000)
            #expect(page.matchCount == 1_000_000)
            var found = QueryResults.none
            measure("search 1M \(sort.rawValue)", budget: 16) {
                found = InventoryQuery.run(query, on: index, limit: 1_000)
            }
            #expect(found.nodes.count == 1_000)
            #expect(found.matchCount == 1_000_000)
        }
        measure("treemap 1M", budget: 16) {
            let frame = Treemap.Rectangle(left: 0, top: 0, width: 900, height: 580)
            let tiles = Treemap.tiles(of: 0, in: index, children: children, frame: frame)
            #expect(tiles.count <= 2_049)
        }
        measure("heaviest files in 1M", budget: 16) {
            let weight = SpaceTrail.heaviest(under: 0, in: index, children: children)
            #expect(weight.items.count == 40)
        }
    }
}
