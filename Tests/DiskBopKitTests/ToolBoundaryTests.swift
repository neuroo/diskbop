//
//  ToolBoundaryTests.swift
//  DiskBopKitTests
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore
@testable import DiskBopKit

@MainActor
@Suite("Tool storage boundaries")
struct ToolBoundaryTests {
    @Test("Built-in model caches and nested agent roots are visible and view only")
    func models() async throws {
        var fixture = try FixtureTree(name: "tool-models")
        defer { fixture.remove() }
        for file in [
            ".cache/torch/hub/checkpoints/model.pt", ".cache/whisper/large.pt",
            ".cache/llama.cpp/weights.gguf", ".cache/huggingface/xet/cache/data_1",
            ".gemini/antigravity/brain/chat/summary", ".gemini/antigravity/logs/agent.log",
            ".gemini/tmp/project/session.json", ".lmstudio/models/a/b/q4.gguf",
            "Library/Caches/llama.cpp/weights.gguf", "Library/Preferences/com.google.antigravity.plist",
            ".cache/claude-cli-nodejs/mcp/session.log", ".agent/cache/data_32",
        ] {
            try fixture.file(file, bytes: 42_000, modified: Date(timeIntervalSince1970: 1_600_000_000))
        }
        let index = try Scan.run(root: fixture.root).get().inventory
        let map = ChildIndex(index)
        let report = ToolStorage.report(in: index, children: map, home: index.rootPath)
        let names = Set(report.tools.map(\.name))
        #expect(names == [
            "PyTorch", "Whisper", "llama.cpp", "Hugging Face", "LM Studio", "Gemini CLI",
            "Antigravity", "Claude", "Agent instructions",
        ])
        #expect(report.bytes == index.totalAllocated)
        #expect(report.tools.flatMap(\.locations).allSatisfy { !$0.canReview })
        let brain = await ToolStorage.files(in: index, children: map, report: report, owner: "Antigravity")
        #expect(brain.results.matchCount == 3)
        #expect(Set(brain.locations.values.map(\.kind)) == [.logs, .settings, .personal])
        let folder = fixture.root.appending(path: ".gemini/antigravity/brain")
        let part = try Scan.run(root: folder).get().inventory
        let partial = ToolStorage.report(in: part, children: ChildIndex(part), home: index.rootPath)
        #expect(partial.tools.first?.name == "Antigravity")
        #expect(partial.tools.first?.locations.first?.kind == .personal)
    }

    @Test("Trash and system indexes are excluded even for specifically chosen folders")
    func trash() throws {
        var fixture = try FixtureTree(name: "tool-trash")
        defer { fixture.remove() }
        for folder in [".Trash", ".Trashes/501", ".Spotlight-V100", ".DocumentRevisions-V100", ".fseventsd"] {
            try fixture.file(folder + "/.codex/log/output.log", bytes: 690)
        }
        let index = try Scan.run(root: fixture.root).get().inventory
        let map = ChildIndex(index)
        let root = index.rootPath
        let report = ToolStorage.report(in: index, children: map, home: root)
        #expect(report.tools.isEmpty)
        let part = try Scan.run(root: fixture.root.appending(path: ".Trash/.codex/log")).get().inventory
        let selected = ToolStorage.report(in: part, children: ChildIndex(part), home: root)
        #expect(selected.tools.isEmpty)
        let nodes = (1..<index.count).compactMap { node -> Int32? in
            StorageBoundary.isInTrash(index.path(of: node)) ? Int32(node) : nil
        }
        #expect(!nodes.isEmpty)
        #expect(ReviewSelection.items(for: nodes, in: index).isEmpty)
        #expect(!ToolStorage.acceptsFolder(
            root + "/.Trash", in: index, children: map, home: root, existing: [:]
        ))
    }

    @Test("Generic files and account names are never suggested as disposable")
    func protected() throws {
        var fixture = try FixtureTree(name: "tool-protected")
        defer { fixture.remove() }
        for name in [
            "logs/notes.txt", "logs/secret.log", "logs/session.log", "cache/weights.bin", "cache/weights.dat",
            "cache/token.blob", "cache/AUTH.cache", "cache/keys.tmp", "cache/model.blob",
            "cache/credentials/data_0", "cache/backups/data_1", "cache/config.json", "logs/output.log",
        ] {
            let old = Date(timeIntervalSince1970: 1_650_000_000)
            try fixture.file(".codex/" + name, bytes: 4_096, modified: old)
        }
        let index = try Scan.run(root: fixture.root).get().inventory
        let map = ChildIndex(index)
        let report = ToolStorage.report(in: index, children: map, home: index.rootPath)
        #expect(report.bytes == index.totalAllocated)
        let hits = ToolStorage.review(across: report, in: index, children: map, before: Date())
        #expect(hits.nodes.map { index.name(of: Int($0)) } == ["output.log"])
    }
}
