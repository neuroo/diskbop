//
//  ToolSearchTests.swift
//  DiskBopKitTests
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore
@testable import DiskBopKit

@Suite("Search the AI & coding report")
struct ToolSearchTests {
    @Test("The same results across the tool and data type views with no nested matches counted twice")
    @MainActor
    func allFiles() async throws {
        let disk = try #require(SampleDisks.toolsModel().selectedDisk)
        let index = try #require(disk.inventory)
        let map = ChildIndex(index)
        let report = ToolStorage.report(in: index, children: map, home: SampleDisks.home)
        let hits = await ToolStorage.files(in: index, children: map, report: report)
        #expect(hits.results.matchedAllocated == report.bytes)
        #expect(hits.locations.count == hits.results.matchCount)
        #expect(Set(hits.results.nodes).count == hits.results.matchCount)
        let nested = try #require(hits.results.nodes.first { index.name(of: Int($0)) == "CLAUDE.md" })
        #expect(hits.locations[nested]?.owner == "Codex")
        #expect(hits.locations[nested]?.kind == .work)
        let parts = report.byType()
        for tool in report.tools + parts {
            let owner = tool.kind == nil ? tool.name : nil
            let files = await ToolStorage.files(
                in: index, children: map, report: report, owner: owner, kind: tool.kind
            )
            #expect(files.results.matchedAllocated == tool.bytes)
            #expect(Set(files.locations.values.map(\.node)) == Set(tool.locations.map(\.node)))
            #expect(tool.counts.values.reduce(0, +) == tool.locations.count)
            #expect(tool.totals.values.reduce(0, +) == tool.bytes)
        }
    }

    @Test("Calendar, size, Unicode name, tool and category combine across hidden roots")
    func combinations() async throws {
        var tree = try FixtureTree(name: "tool-search")
        defer { tree.remove() }
        let now = Date()
        let old = now.addingTimeInterval(-480 * 86_400)
        for folder in [".claude", ".codex", "other"] {
            try tree.file(folder + "/sessions/drafts/Café.jsonl", bytes: 42_000, modified: old)
            try tree.file(folder + "/sessions/drafts/CAFÉ-small.jsonl", bytes: 0, modified: old)
            try tree.file(folder + "/sessions/Café-new.jsonl", bytes: 60_000)
            try tree.file(folder + "/worktrees/Café.jsonl", bytes: 40_000, modified: old)
            try tree.file(folder + "/sessions/old.jsonl", bytes: 42_000, modified: old)
        }
        let index = try Scan.run(root: tree.root).get().inventory
        let map = ChildIndex(index)
        let report = ToolStorage.report(in: index, children: map, home: index.rootPath)
        var filter = ToolFileSearch(scope: .nested, text: "CAFÉ", months: 12, minimum: 1)
        func matches(_ filter: ToolFileSearch) async -> ToolStorage.FilePage {
            let page = ToolFileSearch.Page(filter: filter, folder: 0, after: nil)
            return await page.read(in: index, children: map, now: now, report: report)
        }
        let all = await matches(filter)
        #expect(all.results.matchCount == 4)
        #expect(all.results.matchedLogical == 164_000)
        filter.kind = .history
        let history = await matches(filter)
        #expect(history.results.matchCount == 2)
        filter.owner = "Claude"
        let one = await matches(filter)
        #expect(one.results.matchCount == 1)
        #expect(one.locations.values.first?.owner == "Claude")
        #expect(one.results.matchedLogical == 42_000)
        let copy = try Scan.run(root: tree.root).get().inventory
        let stale = await ToolStorage.files(in: copy, children: ChildIndex(copy), report: report)
        #expect(stale.results.matchCount == 0)
    }

    @Test("No holes or repeats over hundreds of instruction files, independent of sort order")
    func pages() async throws {
        var tree = try FixtureTree(name: "tool-page")
        defer { tree.remove() }
        let sameDate = Date().addingTimeInterval(-740_000)
        for number in 0..<290 {
            try tree.file("repo-\(number)/AGENTS.md", bytes: 16, modified: sameDate)
            if number.isMultiple(of: 7) {
                try tree.file("repo-\(number)/.claude/tasks/output", bytes: 32, modified: sameDate)
            }
        }
        let index = try Scan.run(root: tree.root).get().inventory
        let map = ChildIndex(index)
        let report = ToolStorage.report(in: index, children: map, home: index.rootPath)
        let tool = try #require(report.tools.first { $0.name == "Agent instructions" })
        let locations = [0, 100, 200].flatMap { tool.page(kind: .project, start: $0, limit: 100) }
        #expect(locations.count == 290)
        #expect(locations == tool.locations)
        #expect(tool.page(kind: .cache, start: 0, limit: 100).isEmpty)
        #expect(tool.page(kind: nil, start: Int.max, limit: 10).isEmpty)
        #expect(tool.page(kind: .project, start: -1, limit: 10).isEmpty)
        for sort in FileQuery.Sort.allCases {
            var query = FileQuery()
            query.sort = sort
            let full = await ToolStorage.files(
                in: index, children: map, report: report, query: query, limit: 500
            )
            #expect(full.results.matchCount == 332)
            var seen: [Int32] = []
            while seen.count < 500 {
                let found = await ToolStorage.files(
                    in: index, children: map, report: report, query: query, limit: 27, after: seen.last
                )
                #expect(found.results.matchCount == 332)
                #expect(!found.results.nodes.isEmpty)
                for file in found.results.nodes {
                    #expect(found.locations[file] == full.locations[file])
                }
                seen += found.results.nodes
                if found.results.nodes.isEmpty || !found.results.hasMore { break }
            }
            #expect(seen == full.results.nodes)
        }
    }
}
