//
//  ToolWorkflowTests.swift
//  DiskBopKitTests
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore
@testable import DiskBopKit

@MainActor
@Suite("Agent storage workflows")
struct ToolWorkflowTests {
    private let home = SampleDisks.home
    private let cutoff = Date().addingTimeInterval(-30 * 86_400)

    @Test("Project tools, local models, Xcode agents, editor chats and checkpoints stay visible")
    func sources() throws {
        var fixture = try FixtureTree(name: "tool-rules")
        defer { fixture.remove() }
        var expected: [String: Set<ToolStorage.Kind>] = [:]
        func add(_ path: String, _ tool: String, _ kind: ToolStorage.Kind) throws {
            try fixture.file(path, bytes: 257)
            expected[tool, default: []].insert(kind)
        }
        let xcode = "Library/Developer/Xcode/CodingAssistant/"
        try add(xcode + "ClaudeAgentConfig/projects/saved", "Claude", .history)
        try add(xcode + "codex/log/output.log", "Codex", .logs)
        try add(xcode + "gemini/tmp/file", "Gemini CLI", .history)
        try add(".local/share/claude/versions/app", "Claude", .extensions)
        try add(".codex/worktrees/demo/.github/agents/helper.md", "Codex", .work)
        try add(".copilot/session-state/one/events.jsonl", "GitHub Copilot", .history)
        try add(".cache/huggingface/hub/model/weights", "Hugging Face", .models)
        try add(".ollama/models/blobs/weights", "Ollama", .models)
        try add(".local/share/opencode/opencode.db", "OpenCode", .state)
        try add(".claude/file-history/version", "Claude", .personal)
        try add("repo/.github/agents/helper.md", "GitHub Copilot", .project)
        try add("repo/.vscode/mcp.json", "MCP servers", .project)
        try add("repo/.aider.tags.cache.v4/cache.db", "Aider", .cache)
        try add(".vscode/extensions/anthropic.claude-code-1.0/plugin", "Claude", .extensions)
        let code = "Library/Application Support/Code/User/"
        try add(code + "globalStorage/saoudrizwan.claude-dev/tasks/files", "Cline", .other)
        try add(code + "workspaceStorage/uuid/chatSessions/current", "VS Code Chat", .history)
        try add(".cursor/worktrees/tree/AGENTS.md", "Cursor", .work)
        let index = try Scan.run(root: fixture.root).get().inventory
        let result = ToolStorage.report(in: index, children: ChildIndex(index), home: index.rootPath)
        let values = result.tools.map { ($0.name, Set($0.locations.map(\.kind))) }
        let found = Dictionary(uniqueKeysWithValues: values)
        #expect(found == expected)
        #expect(result.bytes == index.totalAllocated)
        #expect(!result.tools.flatMap(\.locations).contains { $0.canReview })
    }

    @Test("Directly choosing a protected subdirectory keeps it view-only")
    func protectedScope() throws {
        for tail in [
            ".codex/cache/worktrees/demo", ".codex/log/credentials", ".codex/log/.history",
            ".claude/debug/file-history", "Library/Caches/Claude/IndexedDB",
            "Library/Caches/com.openai.codex/Local Storage", ".codex/cache/backups",
        ] {
            let index = SampleDisks.inventory(
                named: "test",
                items: [.file("deadbeefdeadbeef_0", 400, daysAgo: 100), .file("a.log", 169, daysAgo: 60)],
                root: URL(filePath: home + "/" + tail)
            )
            let result = ToolStorage.report(in: index, children: ChildIndex(index), home: home)
            let location = try #require(result.tools.first?.locations.first)
            #expect(!location.canReview)
        }
    }

    @Test("A custom location groups every child once, stays read-only and never grants access")
    func customRoot() throws {
        let path = home + "/Scratch/secondary-store"
        let files: [SampleDisks.Item] = [
            .folder("Scratch", [.folder("secondary-store", [
                .folder("cache", [.file("cache.bin", 800, daysAgo: 356)]),
                .folder("projects", [.file("CLAUDE.md", 800, daysAgo: 345)]),
            ])]),
            .folder(".claude", [.folder("memories", [.file("a", 480, daysAgo: 40)])]),
        ]
        let index = SampleDisks.inventory(named: "test", items: files, root: URL(filePath: home))
        let children = ChildIndex(index)
        let labels = [path: "Second Codex"]
        func accepts(_ name: String, existing: [String: String] = [:]) -> Bool {
            ToolStorage.acceptsFolder(name, in: index, children: children, home: home, existing: existing)
        }
        #expect(accepts(path))
        #expect(!accepts(path, existing: labels))
        #expect(!accepts(path + "/projects", existing: labels))
        #expect(!accepts(home + "/Scratch", existing: labels))
        #expect(!accepts(home + "/.claude"))
        #expect(!accepts(home))
        #expect(!accepts("/outside"))
        let report = ToolStorage.report(in: index, children: children, home: home, customFolders: labels)
        #expect(report.bytes == index.totalAllocated)
        #expect(report.tools.map(\.name) == ["Second Codex", "Claude"])
        #expect(report.tools.first?.locations.count == 2)
        #expect(!report.tools.flatMap(\.locations).contains { $0.canReview })
        let disk = ModelFixtures.mountedDisk(at: index.root)
        disk.toolFolders = labels
        #expect(DiskRecord(disk).rememberedDisk().toolFolders == labels)
        disk.volume = ModelFixtures.volume("locked", at: nil, encrypted: true)
        #expect(DiskRecord(disk).toolFolders == nil)
    }

    @Test("Bulk review accepts unrelated updates, refuses changed files and rechecks on move")
    func review() async throws {
        var fixture = try FixtureTree(name: "tool-trash")
        defer { fixture.remove() }
        let old = cutoff.addingTimeInterval(-3600)
        let base = "Library/Caches/com.openai.codex/Cache_Data/"
        let first = try fixture.file(base + "deadbeefdefecade_0", bytes: 500, modified: old)
        let second = try fixture.file(base + "7a4fd812dd6273ea_1", bytes: 600, modified: old)
        let secret = try fixture.file(base + "auth-token.bin", bytes: 310, modified: old)
        let fresh = try fixture.file(base + "data_0", bytes: 310)
        let work = try fixture.file(".codex/worktrees/app/file.log", bytes: 140, modified: old)
        let app = AppModel(settings: .temporary())
        app.settings.keepsHistory = false
        app.userHome = fixture.root.standardizedFileURL.path
        app.trashDestination = ModelFixtures.trash(in: fixture.root)
        let disk = ModelFixtures.mountedDisk(at: fixture.root, name: "tool-\(UUID())")
        disk.isWatching = false
        ModelFixtures.showing(disk, in: app)
        defer { app.stop() }
        app.showTools(on: disk)
        let original = try Scan.run(root: fixture.root).get().inventory
        let children = ChildIndex(original)
        let report = ToolStorage.report(in: original, children: children, home: original.rootPath)
        let location = try #require(report.tools.first?.locations.first { $0.canReview })
        let page = ToolStorage.review(at: location, in: original, children: children, before: cutoff)
        let nodes = Set(page.nodes)
        #expect(nodes.count == 2)
        var current = original
        try fixture.file("unrelated", bytes: 304)
        _ = InventoryRefresh.apply(dirtyPaths: [original.rootPath], to: &current)
        disk.inventory = current
        disk.childIndex = ChildIndex(current)
        let other = try #require(children.node(for: work.path(), in: original))
        #expect(!app.addToolFiles([other], from: page, in: original, on: disk))
        #expect(app.addToolFiles(nodes, from: page, in: original, on: disk))
        #expect(app.review.chosen.allSatisfy { $0.needsLocalFile })
        try Data(repeating: 3, count: 641).write(to: second)
        _ = InventoryRefresh.apply(dirtyPaths: [second.deletingLastPathComponent().path()], to: &current)
        #expect(!ToolStorage.unchanged(nodes, from: page, since: original, in: current))
        await app.moveToTrash(app.review.chosen)
        #expect(app.lastOutcome?.moved == [first.path()])
        #expect(app.review.chosen.map(\.path) == [second.path()])
        #expect(!FileManager.default.fileExists(atPath: first.path()))
        for file in [second, secret, fresh, work] {
            #expect(FileManager.default.fileExists(atPath: file.path()))
        }
    }
}
