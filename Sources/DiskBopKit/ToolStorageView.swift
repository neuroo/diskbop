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

/// The inspector can keep showing an earlier scan while the watcher runs.
/// SwiftUI retains previous sheet values, so only the open sheet owns the index.
@MainActor
final class ToolInspection {
    struct Snapshot {
        let id = UUID()
        let inventory: Inventory
        let children: ChildIndex
    }

    private(set) var snapshot: Snapshot?

    func open(on disk: Disk, scope: UUID, revision: UInt64) -> UUID? {
        guard snapshot == nil, disk.scopeID == scope, let inventory = disk.inventory(at: revision),
              let children = disk.childIndex, children.accounts(for: inventory) else { return nil }
        let next = Snapshot(inventory: inventory, children: children)
        snapshot = next
        return next.id
    }

    func close() { snapshot = nil }
}

struct ToolStorageView: View {
    let model: AppModel
    let disk: Disk

    @State var byType = false
    @State private var typeGroups: [ToolStorage.Tool]?
    @State private var visibleTool: String?
    @State private var search = ""
    @State private var pendingMove: ItemActions?
    @State private var inspection = ToolInspection()
    @State private var sheet: DetailSheet?
    @State private var loaded: Loaded?
    @State private var available: Int64?

    private struct DetailSheet: Identifiable {
        let id: UUID
        let location: ToolStorage.Location?
        let loaded: Loaded
        let review: Bool
        let filter: ToolFileSearch
    }

    private struct Loaded {
        let id = UUID()
        let scope: UUID
        let generation: UInt64
        let key: UInt64
        let report: ToolStorage.Report
    }

    private struct Request: Equatable {
        let revision: UInt64?
        let home: String
        let folders: [String: String]
        let scope: UUID
        let canReview: Bool
    }

    var body: some View {
        let key = disk.inventory?.revision
        let request = Request(
            revision: key,
            home: model.userHome,
            folders: disk.toolFolders,
            scope: disk.scopeID,
            canReview: disk.allowsFileChanges
        )
        VStack(alignment: .leading, spacing: 0) {
            if let loaded, loaded.scope == disk.scopeID, loaded.generation == disk.inventory?.generation {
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
                                generation: loaded.generation,
                                revision: loaded.key,
                                home: model.userHome,
                                canReveal: disk.volume.isMounted && disk.accessURL != nil &&
                                    loaded.key == key,
                                onExplore: { filter in present(loaded, filter: filter) },
                                canReview: disk.allowsFileChanges && loaded.key == key,
                                onOpen: { item, review in
                                    present(loaded, location: item, review: review)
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
            if let snapshot = inspection.snapshot, snapshot.id == detail.id,
               detail.loaded.scope == disk.scopeID {
                inspector(detail, snapshot: snapshot)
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
            if let sheet, sheet.loaded.scope != disk.scopeID { self.sheet = nil }
            guard let inventory = disk.inventory, inventory.revision == key else { return }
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
            loaded = Loaded(
                scope: request.scope,
                generation: inventory.generation,
                key: inventory.revision,
                report: report
            )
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
        inspection.close()
        pendingMove?.move()
        pendingMove = nil
    }

    private func present(
        _ loaded: Loaded,
        location: ToolStorage.Location? = nil,
        review: Bool = false,
        filter: ToolFileSearch = .init(scope: .nested)
    ) {
        guard sheet == nil, model.selectedDisk === disk, model.tab == .tools,
              let id = inspection.open(on: disk, scope: loaded.scope, revision: loaded.key) else { return }
        sheet = DetailSheet(id: id, location: location, loaded: loaded, review: review, filter: filter)
    }

    @ViewBuilder
    private func inspector(_ detail: DetailSheet, snapshot: ToolInspection.Snapshot) -> some View {
        if detail.review {
            ToolFilePicker(
                model: model,
                disk: disk,
                inventory: snapshot.inventory,
                children: snapshot.children,
                source: detail.location.map { .folder($0, $0.owner) } ?? .all(detail.loaded.report)
            )
        } else {
            ToolInspector(
                disk: disk,
                location: detail.location,
                inventory: snapshot.inventory,
                children: snapshot.children,
                tool: detail.location?.owner ?? "",
                report: detail.location == nil ? detail.loaded.report : nil,
                filter: detail.location == nil ? detail.filter : .init(),
                model: model,
                onMove: { pendingMove = $0; sheet = nil }
            )
        }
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
                Button("All files…") { present(loaded) }
                    .buttonStyle(.bopSoft).fixedSize()
                    .disabled(disk.inventory?.revision != loaded.key)
                    .help("Find files by name, size and date across all tools")
            }
            if let available, disk.allowsFileChanges, available > 0 {
                Button {
                    present(loaded, review: true)
                } label: {
                    Text("Review \(ByteText.short(available)) of caches & logs…").lineLimit(1)
                }
                .buttonStyle(.bopSoft)
                .fixedSize()
                .disabled(disk.inventory?.revision != loaded.key)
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
