//
//  ToolThroughputTests.swift
//  DiskBopCoreTests
//

import Foundation
import Testing
@testable import DiskBopCore

extension ThroughputTests {
    @Test("tool discovery at the normal and upper limits", .enabled(if: isEnabled))
    func toolDiscovery() {
        reportMachine()
        for count in [1_000_000, 5_000_000] {
            let index = Self.syntheticTree(entries: count)
            let children = ChildIndex(index)
            var found = 0
            measure("AI tools \(count)", budget: count == 1_000_000 ? 16 : 60) {
                let report = ToolStorage.report(in: index, children: children, home: index.rootPath)
                found = report.tools.count
            }
            #expect(found == 0)
        }
    }

    @Test("tool discovery with 10,000 instructions and 100,000 old cache files", .enabled(if: isEnabled))
    func toolMatches() async throws {
        reportMachine()
        var index = Self.syntheticInventory(entries: 1_000_000)
        let home = index.rootPath
        let paths = 10_000
        // Model thousands of matches without spending minutes populating a
        // volume. Only names and topology are read by classification.
        let nameOffset = UInt32(index.nameBytes.count)
        index.nameBytes.append(contentsOf: "AGENTS.md".utf8)
        for node in 1...paths {
            index.nameOffset[node] = nameOffset
            index.nameLength[node] = 9
        }
        let cache = paths + 1
        index.nameOffset[cache] = UInt32(index.nameBytes.count)
        index.nameBytes.append(contentsOf: ".codexcache".utf8)
        index.nameLength[cache] = 6
        index.nameOffset[cache + 1] = index.nameOffset[cache] + 6
        index.nameLength[cache + 1] = 5
        index.parent[cache + 1] = Int32(cache)
        index.flags[cache] = Inventory.Flags.directory.rawValue
        index.flags[cache + 1] = Inventory.Flags.directory.rawValue
        for node in (cache + 2)...(cache + 100_001) {
            index.parent[node] = Int32(cache + 1)
            index.nameOffset[node] = UInt32(index.nameBytes.count)
            let key = String(UInt64(node) + (1 << 60), radix: 16) + "_0"
            index.nameBytes.append(contentsOf: key.utf8)
            index.nameLength[node] = UInt16(key.utf8.count)
            index.allocatedSize[node] = Int64(node) * 4096
            index.modified[node] = 100_000
        }
        let children = ChildIndex(index)
        var locations: [ToolStorage.Location] = []
        measure("AI tools 1M with 10k hits", budget: 50) {
            let report = ToolStorage.report(in: index, children: children, home: home)
            locations = report.tools.flatMap(\.locations)
        }
        #expect(locations.count == paths + 1)
        let location = try #require(locations.first(where: { $0.canReview }))
        var files: [Int32] = []
        var count = 0
        measure("AI cache 100k", budget: 50) {
            let page = ToolStorage.review(at: location, in: index, children: children, before: Date())
            files = page.nodes
            count = page.count
        }
        #expect(count == 100_000)
        #expect(files.count == 100)
        #expect(files.first == Int32(cache + 100_001))
        let found = ToolStorage.report(in: index, children: children, home: home)
        try await search(found, in: index, children: children)
    }

    private func search(
        _ report: ToolStorage.Report, in index: Inventory, children: ChildIndex
    ) async throws {
        for sort in FileQuery.Sort.allCases {
            var query = FileQuery()
            query.sort = sort
            var times: [Double] = []
            for _ in 0..<7 {
                let page = await ToolStorage.files(
                    in: index,
                    children: children,
                    report: report,
                    query: query
                )
                #expect(page.results.matchCount == 110_000)
                #expect(page.locations.count == 100)
                times.append(page.results.duration * 1_000)
            }
            self.report("All tool files 110k, \(sort.label), median", times.sorted()[3], budget: 16)
        }
    }
}
