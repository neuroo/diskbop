//
//  ToolStorageTests.swift
//  DiskBopKitTests
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore
@testable import DiskBopKit

@MainActor
@Suite("AI and coding storage")
struct ToolStorageTests {
    typealias Item = SampleDisks.Item
    let home = SampleDisks.home
    let cutoff = Date().addingTimeInterval(-30 * 86_400)

    private func scan(_ items: [Item], root: String? = nil) -> Inventory {
        SampleDisks.inventory(named: "Alex", items: items, root: URL(filePath: root ?? home))
    }

    private func report(_ index: Inventory) -> ToolStorage.Report {
        ToolStorage.report(in: index, children: ChildIndex(index), home: home)
    }

    private func candidates(_ location: ToolStorage.Location, in index: Inventory) -> [String] {
        let nodes = ToolStorage.review(
            at: location, in: index, children: ChildIndex(index), before: cutoff
        ).nodes
        return nodes.map { index.name(of: Int($0)) }
    }

    @Test("The largest tools come first. Nested instructions in worktrees are counted once.")
    func attribution() throws {
        let index = scan(SampleDisks.toolData)
        let result = report(index)
        #expect(!result.partial)
        #expect(result.bytes == index.totalAllocated)
        #expect(result.tools.map(\.name) == [
            "Codex", "Claude", "Ollama", "Cursor", "GitHub Copilot", "Gemini CLI",
        ])
        let codex = try #require(result.tools.first)
        #expect(codex.locations.first?.kind == .work)
        #expect(codex.locations.first?.bytes == 8_100_008_000)
        #expect(codex.locations.filter(\.canReview).map(\.kind) == [.cache, .logs])
        let claude = try #require(result.tools.first { $0.name == "Claude" })
        #expect(claude.locations.map(\.kind) == [.runtime, .history, .personal, .logs])
        #expect(claude.locations.filter(\.canReview).map(\.kind) == [.logs])
        let ollama = try #require(result.tools.first { $0.name == "Ollama" })
        #expect(ollama.locations.first?.kind == .models)
        #expect(!ollama.locations.contains { $0.canReview })
    }

    @Test("Folders named like app data, project instructions, lookalikes and links")
    func boundaries() throws {
        let matched = Item.folder(".claude", [
            .folder("debug", [.file("session.txt", 261, daysAgo: 92)]),
        ])
        let index = scan([
            .file(".codex", 56, daysAgo: 40),
            .folder(".claude-copy", [.file("file", 23, daysAgo: 2)]),
            .folder("Codex", [.file("file", 81, daysAgo: 90)]),
            .folder("extensions", [.folder("github.copilot-fake", [])]),
            Item(name: ".cursor", flags: [.symbolicLink]),
            Item(name: "App.app", flags: [.package, .directory], children: [matched]),
            .folder("repos", [
                matched,
                .file("AGENTS.md", 8, daysAgo: 65),
                .folder(".github", [.file("copilot-instructions.md", 37, daysAgo: 65)]),
            ]),
        ])
        let result = report(index)
        #expect(result.bytes == 261 + 8 + 37)
        #expect(result.tools.map(\.name) == ["Claude", "GitHub Copilot", "Agent instructions"])
        #expect(!result.tools.flatMap(\.locations).contains { $0.canReview })
        let copy = scan([matched], root: home + "-backup")
        #expect(report(copy).bytes == 261)
        #expect(report(copy).tools.first?.locations.first?.canReview == false)
    }

    @Test("The scan can start inside a tool, or at the root of the disk")
    func chosenFolders() throws {
        let log = scan([.file("old.log", 345, daysAgo: 60)], root: home + "/.codex/log")
        let logLocation = try #require(report(log).tools.first?.locations.first)
        #expect(candidates(logLocation, in: log) == ["old.log"])
        let work = scan(SampleDisks.toolData, root: home + "/.codex/worktrees/demo")
        let projects = report(work)
        #expect(projects.tools.count == 1)
        #expect(projects.bytes == work.totalAllocated)
        #expect(projects.tools.first?.locations.first?.kind == .work)
        #expect(projects.tools.first?.locations.first?.canReview == false)
        let disk = scan([.folder("Users", [.folder("Alex", SampleDisks.toolData)])], root: "/")
        #expect(report(disk).bytes == disk.totalAllocated)
        #expect(ChildIndex(disk).node(for: home + "/.codex/log", in: disk) != nil)
    }

    @Test("Only dated old local leaf files in known maintenance locations")
    func eligibleCacheFiles() throws {
        let files: [Item] = [
            .file("f_0add", 20, daysAgo: 60),
            .file("data_2", 1_000, daysAgo: 62),
            .file("data_1", 30, daysAgo: 3),
            .file("data_3", 40, daysAgo: nil),
            .file("data_4", 0, daysAgo: 62),
            .file("metadata.sqlite-wal", 150, daysAgo: 71),
            .file("auth.json", 100, daysAgo: 71),
            .file("credentials", 200, daysAgo: 62),
            .folder("worktrees", [.file("f_02", 400, daysAgo: 52)]),
            .folder(".git", [.file("data_0", 32, daysAgo: 61)]),
            Item(name: "data_5", bytes: 42, daysAgo: 50, flags: [.hardLinked]),
            Item(name: "data_6", bytes: 65, daysAgo: 55, flags: [.symbolicLink]),
            Item(name: "data_7", bytes: 110, daysAgo: 55, flags: [.sharesStorage]),
            Item(name: "data_8", bytes: 100, daysAgo: 40, flags: [.dataless]),
            Item(name: "data_9", bytes: 100, daysAgo: 40, flags: [.hidden]),
        ]
        let index = scan(files, root: home + "/Library/Caches/com.openai.codex")
        let cache = try #require(report(index).tools.first?.locations.first)
        #expect(candidates(cache, in: index) == ["data_2", "f_0add"])
        let logs = scan(files + [
            .file("debug.log.1", 50, daysAgo: 64),
            .file("one.txt", 40, daysAgo: 41),
            .file("session.jsonl", 25, daysAgo: 40),
            .file("debug.log.html", 25, daysAgo: 40),
        ], root: home + "/.claude/debug")
        let log = try #require(report(logs).tools.first?.locations.first)
        #expect(candidates(log, in: logs) == ["debug.log.1", "one.txt"])
    }

    @Test("A different index of the same size, a deleted file or a partial cache invalidates review")
    func staleIndex() throws {
        let root = home + "/.codex/cache"
        let files: [Item] = [.file("f_0add", 123, daysAgo: 45), .file("data_2", 234, daysAgo: 67)]
        var index = scan(files, root: root)
        var children: ChildIndex? = ChildIndex(index)
        let cache = try #require(report(index).tools.first?.locations.first)
        let fresh = scan(files, root: root)
        #expect(candidates(cache, in: fresh).isEmpty)
        #expect(ToolStorage.report(in: index, children: ChildIndex(fresh), home: home).partial)
        _ = InventoryRefresh.forget(paths: [root + "/data_2"], in: &index, children: &children)
        #expect(candidates(cache, in: index).isEmpty)
        let changed = try #require(report(index).tools.first?.locations.first)
        #expect(candidates(changed, in: index) == ["f_0add"])
        index.flags[0] |= Inventory.Flags.stoppedEarly.rawValue
        let partial = report(index)
        #expect(partial.partial)
        #expect(partial.tools.first?.locations.first?.canReview == false)
    }

    @Test("File dates, hidden folders and symlinks on a real disposable tree. No rescan to report.")
    func realMetadata() throws {
        var fixture = try FixtureTree(name: "tool-storage")
        defer { fixture.remove() }
        try fixture.file(".codex/log/old.log", bytes: 1024, modified: cutoff.addingTimeInterval(-500))
        try fixture.file(".codex/log/recent.log", bytes: 1024)
        try fixture.file(".claude/projects/keep", bytes: 4096)
        try fixture.symbolicLink(".codex/log/linked.log", to: ".claude/projects/keep")
        let index = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let children = ChildIndex(index)
        fixture.remove()
        let result = ToolStorage.report(in: index, children: children, home: index.rootPath)
        let codex = try #require(result.tools.first { $0.name == "Codex" })
        let logs = try #require(codex.locations.first)
        #expect(candidates(logs, in: index) == ["old.log"])
        #expect(result.tools.count == 2)
        #expect(result.tools.first { $0.name == "Claude" }?.locations.first?.canReview == false)
    }

    @Test("The tools route clears any unrelated selection and reads one authorized disk")
    func navigation() throws {
        let model = SampleDisks.toolsModel()
        let disk = try #require(model.toolDisk)
        #expect(model.tab == .tools)
        let index = try #require(disk.inventory)
        model.review.toggle(node: 1, in: index)
        model.showTools(on: model.disks[1])
        #expect(model.review.isEmpty)
        #expect(model.selectedDisk === model.disks[1])
        #expect(model.tab == .tools)
    }
}
