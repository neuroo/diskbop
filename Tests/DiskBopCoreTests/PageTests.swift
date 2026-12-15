//
//  PageTests.swift
//  DiskBopCoreTests
//

import Testing
@testable import DiskBopCore

@Suite("Stable pages")
struct PageTests {
    @Test("Whole-folder and recursive pages match sorting the lot, with ties, truncation and unknown dates")
    func allPages() {
        var index = ThroughputTests.syntheticInventory(entries: 5_302)
        for node in 1..<index.count {
            index.allocatedSize[node] = Int64(node % 14)
            index.modified[node] = node.isMultiple(of: 3) ? Inventory.unknownDate : Int32(node % 24)
        }
        let children = ChildIndex(index)
        for sort in FileQuery.Sort.allCases {
            var query = FileQuery()
            query.sort = sort
            let reference = InventoryQuery.run(query, on: index, limit: 6_000)
            for browse in [true, false] {
                var visited = [Int32]()
                for _ in 0..<100 {
                    let result = browse
                        ? InventoryQuery.browse(
                            0,
                            in: index,
                            children: children,
                            query: query,
                            limit: 137,
                            after: visited.last
                        )
                        : InventoryQuery.run(query, on: index, limit: 137, after: visited.last)
                    #expect(result.matchCount == reference.matchCount)
                    #expect(result.matchedAllocated == reference.matchedAllocated)
                    visited += result.nodes
                    #expect(result.hasMore == (visited.count < reference.matchCount))
                    if !result.hasMore { break }
                }
                #expect(visited == reference.nodes)
            }
        }
    }

    @Test("The child map and a column walk agree on narrow searches and the count below the floor")
    func subtree() throws {
        var index = ThroughputTests.syntheticTree(entries: 30_000)
        let children = ChildIndex(index)
        let root = try #require(children.children(of: 0).first)
        let child = try #require(children.children(of: root).first)
        let removed = index.path(of: Int(child))
        var map: ChildIndex? = children
        let forgotten = InventoryRefresh.forget(paths: [removed], in: &index, children: &map)
        #expect(forgotten > 1)
        for scope in [root, 0] {
            var query = FileQuery()
            query.minimumBytes = 512
            query.minimumVisibleBytes = 1_000_000
            query.scope = scope
            query.sort = .oldestFirst
            query.searchText = "1"
            let fallback = InventoryQuery.run(query, on: index)
            let scoped = InventoryQuery.run(query, on: index, children: children)
            #expect(fallback.nodes == scoped.nodes)
            #expect(fallback.matchCount == scoped.matchCount)
            #expect(fallback.hiddenBelowFloor == scoped.hiddenBelowFloor)
            #expect(fallback.matchedLogical == scoped.matchedLogical)
            #expect(fallback.matchedAllocated == scoped.matchedAllocated)
        }
    }
}
