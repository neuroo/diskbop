//
//  ToolFileSearchTests.swift
//  DiskBopKitTests
//

import Foundation
import Testing
import DiskBopCore
import DiskBopFixtures
@testable import DiskBopKit

@Suite("Explore an AI tool's files")
struct ToolFileSearchTests {
    @Test("Date and size apply to files in the chosen tool, even inside hidden folders")
    func dates() async throws {
        var fixture = try FixtureTree(name: "tool-dates")
        defer { fixture.remove() }
        let date = Date()
        let old = date.addingTimeInterval(-500 * 86_400)
        let path = ".codex/worktrees"
        let url = try fixture.directory(path)
        try fixture.file(path + "/repo/.build/main.zip", bytes: 42_000, modified: old)
        try fixture.file(path + "/repo/empty.zip", bytes: 0, modified: old)
        try fixture.file(path + "/repo/new.zip", bytes: 42_000)
        try fixture.file(path + "/repo/other.txt", bytes: 42_000, modified: old)
        try fixture.file(".codex/log/system.zip", bytes: 50_000, modified: old)
        try fixture.file(".claude/projects/second.zip", bytes: 60_000, modified: old)

        let index = try Scan.run(root: fixture.root).get().inventory
        let map = ChildIndex(index)
        let root = try #require(map.node(for: url.path(), in: index))
        let filter = ToolFileSearch(scope: .nested, text: ".zip", months: 12, minimum: 1)
        let request = ToolFileSearch.Page(filter: filter, folder: root, after: nil)
        let page = await request.read(in: index, children: map, now: date)
        #expect(page.nodes.map { index.name(of: Int($0)) } == ["main.zip"])
        #expect(page.matchedLogical == 42_000)
        let browse = ToolFileSearch.Page(filter: .init(), folder: root, after: nil)
        let initial = await browse.read(in: index, children: map, now: date)
        #expect(initial.nodes.map { index.name(of: Int($0)) } == ["repo"])
    }

    @Test("All pages are reachable across 237 equal dates and sizes")
    func tiedPages() async throws {
        var fixture = try FixtureTree(name: "tool-pages")
        defer { fixture.remove() }
        let date = Date()
        let old = date.addingTimeInterval(-400 * 86_400)
        for number in 1...237 { try fixture.file("\(number).log", bytes: 500, modified: old) }
        let index = try Scan.run(root: fixture.root).get().inventory
        let map = ChildIndex(index)
        for scope in ToolFileSearch.Scope.allCases {
            for sort in FileQuery.Sort.allCases {
                let query = ToolFileSearch(scope: scope, sort: sort)
                var cursor: Int32?
                var found = Set<Int32>()
                for count in [100, 100, 37] {
                    let request = ToolFileSearch.Page(filter: query, folder: 0, after: cursor)
                    let page = await request.read(in: index, children: map, now: date)
                    #expect(page.nodes.count == count)
                    #expect(page.matchCount == 237)
                    #expect(page.hasMore == (count == 100))
                    found.formUnion(page.nodes)
                    cursor = page.nodes.last
                }
                #expect(found.count == 237)
            }
        }
    }
}
