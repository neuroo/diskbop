//
//  TopEntriesTests.swift
//  DiskBopCoreTests
//

import Testing
@testable import DiskBopCore

@Suite("Bounded results")
struct TopEntriesTests {
    @Test("The first page always agrees with sorting every row, including equal and unknown dates")
    func topEntries() {
        for pattern in 0..<5 {
            var values = (0..<8_000).map { value($0, pattern: pattern) }
            if pattern == 4 { values[3] = Int(Inventory.unknownDate) }
            for sort in FileQuery.Sort.allCases {
                let ranked = values.indices.sorted { lhs, rhs in
                    let left = values[lhs]
                    let right = values[rhs]
                    if left == right { return lhs < rhs }
                    if sort == .largestFirst { return left > right }
                    if left == Inventory.unknownDate { return false }
                    if right == Inventory.unknownDate { return true }
                    return left < right
                }
                for length in [0, 1, 7, 31, 32, 63, 128, 501, 999, 5_000, 10_000] {
                    var page = TopEntries(limit: length, sort: sort)
                    for node in values.indices {
                        let number = values[node]
                        page.offer(node: Int32(node), size: Int64(number), modified: Int32(number))
                    }
                    let expected = ranked.prefix(length).map { Int32($0) }
                    let actual = page.sorted()
                    #expect(actual == expected)
                }
            }
        }
    }

    private func value(_ node: Int, pattern: Int) -> Int {
        switch pattern {
        case 0: node
        case 1: 8_000 - node
        case 2: 1
        case 3: node % 7
        default: ((node + 551) * (node * 379 + 109)) % 997
        }
    }

    @Test("Traversal order has no effect on ties")
    func equalRank() {
        var page = TopEntries(limit: 30)
        for node in (0...60_000).reversed() { page.offer(node: Int32(node), size: 9) }
        #expect(page.sorted() == (0..<30).map { Int32($0) })
    }

    @Test("Large files cannot displace folders in the Space view")
    func navigable() {
        var index = ThroughputTests.syntheticInventory(entries: 3_000)
        for node in 1...8 {
            index.flags[node] = Inventory.Flags.directory.rawValue
            index.allocatedSize[node] = 1
        }
        let page = InventoryQuery.browse(
            0,
            in: index,
            children: ChildIndex(index),
            query: FileQuery(),
            limit: 6,
            foldersOnly: true
        )
        #expect(page.hasMore)
        #expect(page.nodes == [1, 2, 3, 4, 5, 6])
        #expect(page.matchCount == 8)
        #expect(page.separateLeaves == 2_992)
    }
}
