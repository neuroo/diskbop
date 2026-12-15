//
//  ToolStorageView.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

extension AppModel {
    var toolDisk: Disk? {
        let local = disks.filter { !$0.isMap && $0.volume.isMounted }
        if let current = selectedDisk, local.contains(where: { $0 === current }) { return current }
        return local.first(where: { $0.volume.isRoot }) ?? local.first
    }

    func showTools(on disk: Disk) {
        guard !disk.isMap else { return }
        select(.disk(disk.identity))
        cancelPendingTrash()
        focusedNode = nil
        leaveSift()
        tab = .tools
    }
}

struct ToolSetupView: View {
    let model: AppModel
    let disk: Disk

    var body: some View {
        if disk.state.isBusy {
            ProgressView(disk.filesFreshness ?? "Scanning…")
        } else {
            EmptyState(
                title: "AI & coding storage",
                detail: "Choose your home folder to include hidden app data, or choose a project. "
                    + "DiskBop checks names, dates and sizes without reading your conversations.",
                symbol: "chevron.left.forwardslash.chevron.right"
            ) {
                Button("Choose folder…") { model.requestAccess(for: disk, wholeDisk: false) }
                    .buttonStyle(.bopFilled)
                    .disabled(!disk.volume.isMounted)
            }
        }
    }
}

struct ToolStorageView: View {
    let model: AppModel
    let disk: Disk
    let inventory: Inventory

    @State var byType = false
    @State private var typeGroups: [ToolStorage.Tool]?
    @State private var visibleTool: String?
    @State private var search = ""
    @State private var pendingMove: ItemActions?
    @State private var sheet: DetailSheet?
    @State private var loaded: Loaded?
    @State private var available: Int64?

    private struct DetailSheet: Identifiable {
        let id = UUID()
        let scope: UUID
        let tool: String
        let location: ToolStorage.Location?
        let loaded: Loaded
        let review: Bool
        var filter = ToolFileSearch(scope: .nested)
    }

    private struct Loaded {
        let id = UUID()
        let index: Inventory
        let key: UInt64
        let report: ToolStorage.Report
        let children: ChildIndex
    }

    private struct Request: Equatable {
        let revision: UInt64
        let home: String
        let folders: [String: String]
        let scope: UUID
        let canReview: Bool
    }

    var body: some View {
        let key = inventory.revision
        let request = Request(
            revision: key,
            home: model.userHome,
            folders: disk.toolFolders,
            scope: disk.scopeID,
            canReview: disk.allowsFileChanges
        )
        VStack(alignment: .leading, spacing: 0) {
            if let loaded, loaded.index.rootPath == inventory.rootPath,
               loaded.index.generation == inventory.generation {
                heading(loaded)
                Divider()
                if loaded.report.tools.isEmpty {
                    EmptyState(
                        title: "No recognized tools in this scan",
                        detail: "Check your home folder to include hidden data for Codex, Claude, "
                            + "Cursor, Ollama and other tools.",
                        symbol: "folder.badge.questionmark"
                    ) {
                        if disk.volume.isMounted {
                            Button("Choose folder…") { model.requestAccess(for: disk, wholeDisk: false) }
                                .buttonStyle(.bopSoft)
                        }
                    }
                } else {
                    let groups = byType ? (typeGroups ?? []) : loaded.report.tools
                    let tools = groups.filter { tool in
                        search.isEmpty || tool.name.localizedCaseInsensitiveContains(search)
                    }
                    let active = tools.first(where: { $0.id == visibleTool }) ?? tools.first
                    HStack(spacing: 0) {
                        toolList(tools, selected: active?.id)
                        Divider()
                        if let tool = active {
                            ToolDetail(
                                model: model,
                                disk: disk,
                                tool: tool,
                                inventory: loaded.index,
                                home: model.userHome,
                                canReveal: disk.volume.isMounted && disk.accessURL != nil &&
                                    loaded.key == key,
                                onExplore: { filter in explore(loaded, filter: filter) },
                                canReview: disk.allowsFileChanges && loaded.key == key,
                                onOpen: { item, review in
                                    sheet = DetailSheet(
                                        scope: disk.scopeID,
                                        tool: item.owner,
                                        location: item,
                                        loaded: loaded,
                                        review: review
                                    )
                                }
                            )
                            .id(tool.id)
                        } else if byType && typeGroups == nil {
                            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            EmptyState(title: "No matches", symbol: "magnifyingglass") {
                                Button("Clear search") { search = "" }.buttonStyle(.bopQuiet)
                            }
                        }
                    }
                }
            } else {
                ProgressView("Checking the index…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Palette.surface)
        .sheet(item: $sheet, onDismiss: finishInspector) { detail in
            if detail.review {
                ToolFilePicker(
                    model: model,
                    disk: disk,
                    inventory: detail.loaded.index,
                    children: detail.loaded.children,
                    source: detail.location.map { .folder($0, detail.tool) } ?? .all(detail.loaded.report)
                )
            } else {
                ToolInspector(
                    disk: disk,
                    location: detail.location,
                    inventory: detail.loaded.index,
                    children: detail.loaded.children,
                    tool: detail.tool,
                    report: detail.location == nil ? detail.loaded.report : nil,
                    filter: detail.location == nil ? detail.filter : .init(),
                    model: model,
                    onMove: { pendingMove = $0; sheet = nil }
                )
            }
        }
        .onChange(of: byType) { search = ""; visibleTool = nil }
        .task(id: byType ? loaded?.id : nil) {
            guard byType, let loaded, typeGroups == nil else { return }
            let groups = await Self.group(loaded.report)
            guard !Task.isCancelled else { return }
            typeGroups = groups
        }
        .task(id: request) {
            if let sheet, sheet.scope != disk.scopeID { self.sheet = nil }
            let children: ChildIndex
            if let cached = disk.childIndex, cached.accounts(for: inventory) {
                children = cached
            } else {
                children = await ScanService.childIndex(of: inventory)
            }
            guard !Task.isCancelled,
                  let report = await model.loadTools(on: disk, inventory: inventory, children: children),
                  !Task.isCancelled, let current = disk.inventory, current.revision == key,
                  children.accounts(for: current), request.home == model.userHome,
                  request.folders == disk.toolFolders, request.scope == disk.scopeID else { return }
            if disk.childIndex?.accounts(for: current) != true { disk.childIndex = children }
            available = nil
            typeGroups = nil
            loaded = Loaded(index: inventory, key: key, report: report, children: children)
            let bytes = await model.toolCandidates(
                on: disk, inventory: inventory, children: children, report: report
            )
            guard !Task.isCancelled, disk.inventory?.revision == key else { return }
            available = bytes
        }
    }

    nonisolated private static func group(_ report: ToolStorage.Report) async -> [ToolStorage.Tool] {
        report.byType()
    }

    private func finishInspector() {
        pendingMove?.move()
        pendingMove = nil
    }

    private func explore(_ loaded: Loaded, filter: ToolFileSearch) {
        sheet = DetailSheet(
            scope: disk.scopeID,
            tool: "",
            location: nil,
            loaded: loaded,
            review: false,
            filter: filter
        )
    }

    private func heading(_ loaded: Loaded) -> some View {
        let report = loaded.report
        return HStack(spacing: 10) {
            let count = report.tools.count
            let size = (report.partial ? "At least " : "") + ByteText.short(report.bytes)
            Text(size).font(.display(15, .medium)).monospacedDigit()
            Text("across \(count) \(count == 1 ? "tool" : "tools")").lineLimit(1)
                .font(.display(13)).foregroundStyle(Palette.inkSoft)
            if report.partial {
                Label("Partial scan", systemImage: "info.circle")
                    .font(.system(size: 12)).foregroundStyle(Palette.warning)
                    .help("Some items could not be indexed, so the actual size may be larger.")
            }
            Spacer(minLength: 0)
            if count > 0 {
                Button("All files…") { explore(loaded, filter: .init(scope: .nested)) }
                    .buttonStyle(.bopSoft).fixedSize()
                    .help("Find files by name, size and date across all tools")
            }
            if let available, disk.allowsFileChanges, available > 0 {
                Button {
                    sheet = DetailSheet(
                        scope: disk.scopeID,
                        tool: "",
                        location: nil,
                        loaded: loaded,
                        review: true
                    )
                } label: {
                    Text("Review \(ByteText.short(available)) of caches & logs…").lineLimit(1)
                }
                .buttonStyle(.bopSoft)
                .fixedSize()
                .disabled(inventory.revision != loaded.key)
                .help("Review local caches and logs last changed over 30 days ago, across all tools")
                .accessibilityHint("Show old caches and logs across all tools")
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
    }

    private func toolList(_ tools: [ToolStorage.Tool], selected: String?) -> some View {
        VStack(spacing: 0) {
            Picker("Group by", selection: $byType) {
                Text("By tool").tag(false)
                Text("By type").tag(true)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
            .padding(.top, 12)
            TextField(byType ? "Find a type" : "Find a tool", text: $search)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 12)
                .padding(.top, 9)
            groupButtons(tools, selected: selected)
                .id(byType)
        }
        .frame(width: 223)
        .background(Palette.chrome)
    }

    private func groupButtons(_ tools: [ToolStorage.Tool], selected: String?) -> some View {
        ScrollView {
            LazyVStack(spacing: 4) {
                ForEach(tools) { tool in
                    Button {
                        visibleTool = tool.id
                    } label: {
                        VStack(spacing: 7) {
                            HStack {
                                Text(tool.name).font(.display(13, .medium)).lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 4)
                                Text(ByteText.short(tool.bytes)).font(.system(size: 12)).monospacedDigit()
                            }
                            let largest = Double(max(1, tools[0].bytes))
                            CapacityBar(fraction: Double(tool.bytes) / largest, height: 4)
                        }
                        .padding(10)
                        .background(tool.id == selected ? Palette.accentSoft : .clear,
                                    in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(tool.id == selected ? .isSelected : [])
                    .buttonStyle(.plain)
                }
            }.padding(9)
        }
    }
}
