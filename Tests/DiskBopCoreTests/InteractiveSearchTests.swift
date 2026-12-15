//
//  InteractiveSearchTests.swift
//  DiskBopCoreTests
//

import Foundation
import Testing
@testable import DiskBopCore

@Suite("Interactive query equivalence")
struct InteractiveSearchTests {
    private func check(_ actual: QueryResults, against reference: QueryResults) {
        #expect(actual.nodes == reference.nodes)
        #expect(actual.hasMore == reference.hasMore)
        #expect(actual.matchCount == reference.matchCount)
        #expect(actual.hiddenBelowFloor == reference.hiddenBelowFloor)
        #expect(actual.matchedAllocated == reference.matchedAllocated)
        #expect(actual.matchedLogical == reference.matchedLogical)
    }

    @Test("Partitions produce the same order, totals, dates and cursors as the serial filter")
    func parallel() async {
        let now = Date()
        var index = ThroughputTests.syntheticInventory(entries: 700_021)
        let special = "Photo-École.mov"
        let offset = UInt32(index.nameBytes.count)
        index.nameBytes.append(contentsOf: special.utf8)
        for node in [1, 52_242, 350_010, 350_011, 700_021] {
            index.nameOffset[node] = offset
            index.nameLength[node] = UInt16(special.utf8.count)
            index.allocatedSize[node] = 50_001
            index.modified[node] = Inventory.unknownDate
        }
        var unicode = FileQuery()
        unicode.searchText = "e\u{301}COLE"
        let matched = await InventoryQuery.search(unicode, on: index)
        #expect(matched.nodes == [1, 52_242, 350_010, 350_011, 700_021])
        var oldest = FileQuery()
        oldest.sort = .oldestFirst
        oldest.minimumVisibleBytes = 10_000_000
        oldest.age = .between(from: now.addingTimeInterval(-43_000_000), to: now)
        var hidden = FileQuery()
        hidden.searchText = "FILE-7"
        hidden.kinds = [.archive, .video]
        hidden.minimumBytes = 10_240
        for query in [oldest, unicode, hidden] {
            var cursor: Int32?
            for _ in 0..<2 {
                let serial = InventoryQuery.run(query, on: index, limit: 3, now: now, after: cursor)
                let actual = await InventoryQuery.search(query, on: index, limit: 3, now: now, after: cursor)
                check(actual, against: serial)
                cursor = actual.nodes.last
            }
        }
        let count = await InventoryQuery.search(oldest, on: index, limit: 0, now: now)
        check(count, against: InventoryQuery.run(oldest, on: index, limit: 0, now: now))
    }

    @Test("Cancellation returns no partial page")
    func cancelled() async {
        let index = ThroughputTests.syntheticInventory(entries: 500)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await InventoryQuery.search(FileQuery(), on: index)
        }
        let result = await task.value
        #expect(result.nodes.isEmpty)
        #expect(result.matchCount == 0)
    }
}
