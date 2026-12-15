//
//  ScreenshotTests+Tools.swift
//  DiskBopKitTests
//

import Foundation
import SwiftUI
import Testing
@testable import DiskBopCore
@testable import DiskBopKit

extension SampleDisks {
    static let home = "/Users/Alex"
    static let toolData: [Item] = [
        .folder(".codex", [
            .folder("worktrees", [
                .folder("Storefront", [
                    .file("build", 5_200_000_000, daysAgo: 4),
                    .file("CLAUDE.md", 8_000, daysAgo: 9),
                ]),
                .folder("Desktop app", [.file("artifacts", 2_100_000_000, daysAgo: 16)]),
                .folder("Docs site", [
                    .file("site-build.zip", 450_000_000, daysAgo: 103),
                    .file("design-review.mov", 220_000_000, daysAgo: 151),
                    .file("components.tar", 90_000_000, daysAgo: 238),
                    .file("walkthrough.mp4", 40_000_000, daysAgo: 116)
                ]),
            ]),
            .folder("sessions", [.file("conversation.jsonl", 2_500_000_000, daysAgo: 40)]),
            .folder("archived_sessions", [.file("earlier.jsonl", 461_000_000, daysAgo: 365)]),
            .folder("memories_v2", [.file("journal.md", 58_000_000, daysAgo: 20)]),
            .folder("skills", [.file("bundle", 12_000_000, daysAgo: 31)]),
            .folder("log", [
                .file("codex-tui.log.1", 165_000_000, daysAgo: 46),
                .file("codex-tui.log.2", 112_000_000, daysAgo: 91),
                .file("codex-tui.log.3", 88_000_000, daysAgo: 94),
                .file("codex-tui.log.4.gz", 56_000_000, daysAgo: 109),
                .file("codex-tui.log", 32_000_000, daysAgo: 1),
            ]),
            .file("config.toml", 4_096, daysAgo: 12),
            .file("state.sqlite", 23_000_000, daysAgo: 1),
        ]),
        .folder(".claude", [
            .folder("projects", [.file("project.jsonl", 3_120_000_000, daysAgo: 40)]),
            .folder("file-history", [.file("draft", 2_100_000_000, daysAgo: 12)]),
            .folder("debug", [.file("cli.txt", 292_000_000, daysAgo: 60)]),
        ]),
        .folder(".ollama", [.folder("models", [.file("model", 7_200_000_000, daysAgo: 36)])]),
        .folder(".cursor", [.folder("extensions", [.file("tools", 940_000_000, daysAgo: 3)])]),
        .folder(".gemini", [.folder("history", [.file("notes", 256_000_000, daysAgo: 1)])]),
        .folder(".vscode", [.folder("extensions", [
            .folder("github.copilot-chat-1.0", [.file("entry", 290_000_000, daysAgo: 150)]),
        ])]),
        .folder("Library", [
            .folder("Caches", [
                .folder("com.openai.codex", [
                    .file("data_0", 620_000_000, daysAgo: 91),
                    .file("data_1", 580_000_000, daysAgo: 48),
                    .file("data_2", 270_000_000, daysAgo: 9),
                ]),
            ]),
            .folder("Application Support", [
                .folder("Claude", [.folder("vm_bundles", [.file("disk", 3_210_000_000, daysAgo: 8)])]),
            ]),
        ]),
    ]

    static func toolsModel() -> AppModel {
        let model = model(selecting: 0)
        let disk = model.disks[0]
        model.userHome = home
        let index = inventory(named: "Alex", items: toolData, root: URL(filePath: home))
        disk.accessURL = index.root
        disk.inventory = index
        disk.childIndex = ChildIndex(index)
        model.showTools(on: disk)
        return model
    }
}

extension ScreenshotTests {
    @Test("AI and coding storage", .enabled(if: isEnabled))
    func toolScreens() async throws {
        let model = SampleDisks.toolsModel()
        let disk = try #require(model.selectedDisk)
        let index = try #require(disk.inventory)
        let children = try #require(disk.childIndex)
        let report = ToolStorage.report(in: index, children: children, home: model.userHome)
        let tool = try #require(report.tools.first { $0.name == "Codex" })
        let location = try #require(tool.locations.first { $0.kind == .logs })
        try await renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1120, height: 740),
            named: "32-ai-coding"
        )
        try await renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 900, height: 620),
            named: "32-ai-compact"
        )
        try await renderBoth(
            ToolStorageView(model: model, disk: disk, inventory: index, byType: true),
            size: CGSize(width: 825, height: 585),
            named: "36-ai-by-type"
        )
        let work = try #require(tool.locations.first { $0.kind == .work })
        try await renderBoth(
            ToolInspector(disk: disk, location: work, inventory: index, children: children, tool: tool.name),
            size: CGSize(width: 684, height: 518),
            named: "34-ai-worktrees"
        )
        try await oldFiles(disk: disk, work: work, index: index, children: children, tool: tool)
        try await allAgentFiles(disk: disk, index: index, children: children, report: report)
        try await renderBoth(
            ToolFilePicker(
                model: model,
                disk: disk,
                inventory: index,
                children: children,
                source: .folder(location, tool.name)
            ),
            size: CGSize(width: 640, height: 525),
            named: "33-ai-review"
        )
        try await renderBoth(
            ToolFilePicker(
                model: model,
                disk: disk,
                inventory: index,
                children: children,
                source: .all(report)
            ),
            size: CGSize(width: 640, height: 525),
            named: "35-ai-all-tools"
        )
    }

    @Test("AI storage in the menu bar", .enabled(if: isEnabled))
    func toolMenuScreen() async throws {
        let model = SampleDisks.toolsModel()
        let disk = try #require(model.selectedDisk)
        let index = try #require(disk.inventory)
        let children = try #require(disk.childIndex)
        _ = await model.loadTools(on: disk, inventory: index, children: children)
        try await renderBoth(
            MenuContent(model: model)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(Palette.surface),
            size: CGSize(width: 300, height: 412),
            named: "39-ai-menu"
        )
    }

    private func allAgentFiles(
        disk: Disk, index: Inventory, children: ChildIndex, report: ToolStorage.Report
    ) async throws {
        try await renderBoth(
            ToolInspector(
                disk: disk,
                location: nil,
                inventory: index,
                children: children,
                tool: "",
                report: report,
                filter: .init(scope: .nested)
            ),
            size: CGSize(width: 742, height: 544),
            named: "38-ai-files"
        )
    }

    private func oldFiles(
        disk: Disk, work: ToolStorage.Location, index: Inventory, children: ChildIndex, tool: ToolStorage.Tool
    ) async throws {
        let filter = ToolFileSearch(scope: .nested, sort: .oldestFirst, months: 3, minimum: 1_048_576)
        try await renderBoth(
            ToolInspector(
                disk: disk,
                location: work,
                inventory: index,
                children: children,
                tool: tool.name,
                filter: filter
            ),
            size: CGSize(width: 684, height: 518),
            named: "37-ai-old-files"
        )
    }
}
