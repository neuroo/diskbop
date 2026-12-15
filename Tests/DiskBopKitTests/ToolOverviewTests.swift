//
//  ToolOverviewTests.swift
//  DiskBopKitTests
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore

@MainActor
@Suite("AI storage by type and by tool")
struct ToolOverviewTests {
    private let home = SampleDisks.home
    private let cutoff = Date().addingTimeInterval(-30 * 86_400)
    typealias Item = SampleDisks.Item

    @Test("Local model formats, installed apps, settings and package-managed tools are view only")
    func installed() throws {
        var fixture = try FixtureTree(name: "tool-types")
        defer { fixture.remove() }
        func add(_ path: String) throws {
            try fixture.file(path, bytes: 32_000, modified: cutoff.addingTimeInterval(-1_000))
        }
        try add("Library/Preferences/com.openai.codex.plist")
        try add(".codex/config.toml")
        try add(".codex/state_5.sqlite-wal")
        try add(".claude.json")
        try add(".claude/project/weights.gguf")
        try add("Downloads/Model-7B.GGuF")
        try add("Downloads/model-weights.safetensors")
        try add("Applications/Cursor.app/Contents/Resources/.codex/log/cache.log")
        try add("node_modules/@anthropic-ai/claude-code/cli.js")
        try add("node_modules/@openai/codex/bin/codex")
        try add("homebrew/Caskroom/claude-code/1/claude")
        try add("homebrew/Cellar/gemini-cli/1/gemini")
        let index = try Scan.run(root: fixture.root).get().inventory
        let result = ToolStorage.report(in: index, children: ChildIndex(index), home: index.rootPath)
        let groups = Dictionary(uniqueKeysWithValues: result.byType().map { ($0.name, $0) })
        #expect(groups["Models & datasets"]?.locations.count == 2)
        #expect(groups["Installed apps & tools"]?.locations.count == 5)
        #expect(groups["Settings & accounts"]?.locations.count == 3)
        #expect(groups["Databases & local state"]?.locations.count == 1)
        #expect(result.bytes == index.totalAllocated)
        #expect(result.tools.flatMap(\.locations).allSatisfy { !$0.canReview })
        #expect(groups.values.reduce(Int64(0)) { $0 + $1.bytes } == result.bytes)
        #expect(result.tools.contains { $0.name == "Cursor" })
        #expect(result.tools.allSatisfy { tool in tool.locations.allSatisfy { $0.owner == tool.name } })
    }

    @Test("App and package detection obey path boundaries and reject lookalikes")
    func lookalikes() {
        let items: [Item] = [
            .folder("notnode_modules", [.folder("@openai", [.folder("codex", [])])]),
            .folder("node_modules", [.folder("@openai", [.folder("codex-not-real", [])])]),
            .folder("Scratch", [Item(name: "Claude.app", flags: [.directory, .package])]),
            .folder("NotApplications", [Item(name: "Codex.app", flags: [.directory, .package])]),
            .folder("Applications", [Item(name: "Claude 2.app", flags: [.directory, .package])]),
            .folder("test.gguf", [.file("movie.mov", 600, daysAgo: 31)]),
            .file("test.gguf.part", 1_000, daysAgo: 50),
            .file("archive.safeTENSOR", 1_100, daysAgo: 60),
            .file("com.openai.codex.plist", 625, daysAgo: 550),
            .file("S", 12, daysAgo: 330),
        ]
        let index = SampleDisks.inventory(named: "Test", items: items, root: URL(filePath: home))
        let report = ToolStorage.report(in: index, children: ChildIndex(index), home: home)
        #expect(report.tools.isEmpty)
    }

    @Test("Count only and every ranked page refer to the same eligible old files")
    func acrossTools() throws {
        let logs = (0..<103).map { Item.file("entry\($0).log", 3_900, daysAgo: 90) }
        let cache = (0..<123).map { Item.file("data_\($0)", 3_900, daysAgo: 90) }
        let items: [Item] = [
            .folder(".claude", [
                .folder("debug", logs),
                .folder("projects", logs),
                .folder("file-history", logs),
                .folder("worktrees", [.folder("Old", logs)]),
            ]),
            .folder(".codex", [
                .folder("cache", cache),
                .folder("sessions", logs),
                .folder("log", [
                    .file("recent.log", 30_000_000, daysAgo: 2),
                    .file("trace.log", 50_001, daysAgo: 120),
                ]),
            ]),
        ]
        let index = SampleDisks.inventory(named: "Test", items: items, root: URL(filePath: home))
        let children = ChildIndex(index)
        let report = ToolStorage.report(in: index, children: children, home: home)
        func matches(_ limit: Int, after cursor: Int32? = nil) -> ToolStorage.Review {
            ToolStorage.review(
                across: report, in: index, children: children, before: cutoff, limit: limit, after: cursor
            )
        }
        let total = matches(0)
        #expect(total.nodes.isEmpty)
        #expect(total.count == 227)
        #expect(total.bytes == 50_001 + 3_900 * 226)
        var page = matches(100)
        #expect(index.name(of: Int(try #require(page.nodes.first))) == "trace.log")
        var all: [Int32] = []
        var owners: Set<String> = []
        while !page.nodes.isEmpty {
            #expect(page.count == total.count)
            #expect(page.bytes == total.bytes)
            let accepted = ToolStorage.unchanged(Set(page.nodes), from: page, since: index, in: index)
            #expect(accepted)
            all.append(contentsOf: page.nodes)
            owners.formUnion(page.nodes.compactMap { page.tool(for: $0, in: index) })
            if !page.hasMore || all.count > total.count { break }
            let previous = try #require(page.nodes.last)
            page = matches(100, after: previous)
            #expect(!ToolStorage.unchanged([previous], from: page, since: index, in: index))
        }
        #expect(all.count == total.count)
        #expect(Set(all).count == total.count)
        #expect(owners == ["Codex", "Claude"])
        #expect(all == matches(Int.max).nodes)
    }
}
