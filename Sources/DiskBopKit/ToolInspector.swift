//
//  ToolInspector.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

struct ToolHeader: View {
    let model: AppModel
    let disk: Disk
    @State private var editingFolders = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 12) {
                Text("AI & coding").font(.display(18)).fixedSize()
                Menu {
                    let disks = model.disks.filter {
                        !$0.isMap && ($0.volume.isMounted || $0.inventory != nil)
                    }
                    ForEach(disks) { item in
                        Button(item.volume.name) { model.showTools(on: item) }
                    }
                } label: {
                    Text(disk.volume.name).lineLimit(1).truncationMode(.middle)
                }
                .frame(maxWidth: 172)
                .help("Choose a disk")
                Spacer(minLength: 0)
                if disk.state != .locked { DiskControls(model: model, disk: disk).fixedSize() }
            }
            if let inventory = disk.inventory {
                HStack(spacing: 10) {
                    Text("Includes hidden folders in \(inventory.rootPath)")
                        .lineLimit(1).truncationMode(.middle).help(inventory.rootPath)
                    Spacer(minLength: 0)
                    if disk.volume.isMounted {
                        Button("Tool folders…") { editingFolders = true }
                            .buttonStyle(.link).fixedSize()
                            .help("Include a tool that stores its data in a custom folder")
                        Button("Change folder…") { model.requestAccess(for: disk, wholeDisk: false) }
                            .buttonStyle(.link).fixedSize()
                    }
                }
                .font(.system(size: 12)).foregroundStyle(Palette.inkSoft)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 13)
        .sheet(isPresented: $editingFolders) { ToolFoldersView(model: model, disk: disk) }
    }
}

/// Independent of the global hidden/small file filters. A manual move opens
/// the confirmation on the owning disk after the inspector dismisses.
struct ToolInspector: View {
    let disk: Disk
    let location: ToolStorage.Location?
    let inventory: Inventory
    let children: ChildIndex
    let tool: String
    var report: ToolStorage.Report?

    @Environment(\.dismiss) private var dismiss
    @State private var trail: [Int32] = []
    @State private var result: ToolStorage.FilePage?
    private var page: QueryResults? { result?.results }
    @State private var completed: ToolFileSearch.Page?
    @State private var cursors: [Int32] = []
    @State private var date = Date()
    @State var filter = ToolFileSearch()
    var model: AppModel?
    var onMove: ((ItemActions) -> Void)?

    private var folder: Int32 { trail.last ?? location?.node ?? 0 }
    private var request: ToolFileSearch.Page {
        ToolFileSearch.Page(filter: filter, folder: folder, after: cursors.last)
    }

    var body: some View {
        let input = request
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if let page, completed == input {
                if page.nodes.isEmpty {
                    EmptyState(
                        title: filter.text.isEmpty && filter.scope == .folder
                            ? "No indexed files" : "No files match these filters",
                        symbol: "folder"
                    )
                } else {
                    contents(page)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            footer
        }
        .frame(width: report == nil ? 684 : 742, height: report == nil ? 518 : 544)
        .background(Palette.surface)
        .task(id: input) {
            let matches = await input.read(in: inventory, children: children, now: date, report: report)
            guard !Task.isCancelled, input == request else { return }
            result = matches
            completed = input
        }
        .onChange(of: filter) { cursors.removeAll() }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if let page, completed == request {
                Text("\(Count.items(page.matchCount)) · \(ByteText.short(page.matchedAllocated))")
                    .foregroundStyle(Palette.inkSoft).monospacedDigit()
                if page.hasMore || !cursors.isEmpty {
                    paging(page)
                }
            }
            Spacer(minLength: 0)
            if disk.inventory?.revision != inventory.revision {
                Text("Earlier scan").font(.caption).foregroundStyle(Palette.inkSoft)
            }
            Button("Done") { dismiss() }.buttonStyle(.bopSoft).keyboardShortcut(.cancelAction)
        }
        .padding(14)
    }

    private func paging(_ page: QueryResults) -> some View {
        let start = cursors.count * ToolFileSearch.pageSize
        return HStack(spacing: 6) {
            Button {
                if !cursors.isEmpty { cursors.removeLast() }
            } label: { Image(systemName: "chevron.left") }
                .disabled(cursors.isEmpty).help("Previous page").accessibilityLabel("Previous page")
            Text("\(start + 1)–\(start + page.nodes.count)").font(.caption).monospacedDigit()
            Button {
                if page.hasMore, let last = page.nodes.last { cursors.append(last) }
            } label: { Image(systemName: "chevron.right") }
                .disabled(!page.hasMore).help("Next page").accessibilityLabel("Next page")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let location {
                HStack {
                    Text("\(tool) · \(location.kind.rawValue)").font(.display(17))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Picker("Show", selection: $filter.scope) {
                        ForEach(ToolFileSearch.Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    .help("All files includes files inside subfolders")
                }
                Text(location.kind.summary).foregroundStyle(Palette.inkSoft)
            } else {
                Text("AI & coding files").font(.display(17))
                let hint = "Filter by size or date. Right-click a file for actions."
                Text(filter.kind?.summary ?? hint)
                    .foregroundStyle(Palette.inkSoft)
            }
            HStack(spacing: 8) {
                if let report {
                    ToolScopePickers(report: report, filter: $filter)
                } else {
                    Button {
                        if !trail.isEmpty { trail.removeLast(); reset() }
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .disabled(trail.isEmpty).help("Back").accessibilityLabel("Back")
                    let path = inventory.path(of: Int(folder))
                    Text(path).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                        .help(path).textSelection(.enabled)
                }
                Spacer(minLength: 0)
                TextField("Find by name", text: $filter.text)
                    .textFieldStyle(.roundedBorder).frame(width: 145)
                Picker("Sort", selection: $filter.sort) {
                    ForEach(FileQuery.Sort.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden().fixedSize()
            }
            if filter.scope == .nested { filters }
        }
        .padding(16)
    }

    private var filters: some View {
        HStack(spacing: 12) {
            Picker("Last modified", selection: $filter.months) {
                Text("Any time").tag(0)
                ForEach(ToolFileSearch.ages, id: \.self) { months in
                    Text(months == 1 ? "Over a month ago" : "Over \(months) months ago").tag(months)
                }
            }
            .fixedSize()
            Picker("Size", selection: $filter.minimum) {
                Text("Any size").tag(Int64(0))
                ForEach(ToolFileSearch.sizes, id: \.self) { size in
                    Text("At least \(ByteText.short(size))").tag(size)
                }
            }
            .fixedSize()
            Spacer(minLength: 0)
            if filter.months > 0 || filter.minimum > 0 || !filter.text.isEmpty
                || filter.owner != nil || filter.kind != nil {
                Button("Clear filters") {
                    filter.months = 0
                    filter.minimum = 0
                    filter.owner = nil
                    filter.kind = nil
                    filter.text = ""
                }
                .buttonStyle(.link)
            }
        }
        .font(.system(size: 12))
    }

    private func reset() {
        filter.text = ""
        cursors.removeAll()
    }

    private func contents(_ page: QueryResults) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(page.nodes, id: \.self) { node in
                    row(node)
                    Divider()
                }
            }
            .padding(.horizontal, 16)
        }
        .id(cursors.last)
    }

    private func label(for index: Int, name: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Text(name).lineLimit(1).truncationMode(.middle).help(name)
                if let origin = result?.locations[Int32(index)] {
                    Text("· \(origin.owner)").font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Palette.accent).lineLimit(1).help(origin.kind.rawValue)
                }
            }
            if filter.scope == .nested {
                let parent = inventory.path(of: Int(inventory.parent[index]))
                Text(parent).font(.system(size: 11)).foregroundStyle(Palette.inkSoft)
                    .lineLimit(1).truncationMode(.middle).help(parent)
            }
        }
    }

    private func row(_ node: Int32) -> some View {
        let index = Int(node)
        let path = inventory.path(of: index)
        let actions = model.map { ItemActions($0, disk, inventory, node) }
        let navigable = InventoryQuery.isNavigable(node, in: inventory)
        let name = inventory.name(of: index)
        let date = inventory.modifiedDate(of: index)
        let flags = inventory.flags(of: index)
        return HStack(spacing: 10) {
            ToolRowLink(
                opens: navigable,
                action: {
                    trail.append(node)
                    reset()
                },
                content: {
                    HStack(spacing: 10) {
                        Image(systemName: navigable ? "folder" : "doc")
                            .foregroundStyle(navigable ? Palette.accent : Palette.inkSoft).frame(width: 18)
                        label(for: index, name: name)
                        Spacer(minLength: 0)
                        if flags.contains(.dataless) { Image(systemName: "icloud").help("Only in iCloud") }
                        if flags.contains(.unreadable) { Image(systemName: "lock").help("Unavailable") }
                        Text(date?.formatted(date: .abbreviated, time: .omitted) ?? "Unknown date")
                            .font(.system(size: 12)).foregroundStyle(Palette.inkSoft)
                        Text(ByteText.short(inventory.allocatedSize[index]))
                            .monospacedDigit().frame(width: 82, alignment: .trailing)
                        Image(systemName: "chevron.right").font(.system(size: 10))
                            .opacity(navigable ? 1 : 0)
                    }
                    .contentShape(Rectangle())
                }
            )
            if disk.volume.isMounted, disk.accessURL != nil,
               disk.inventory?.generation == inventory.generation {
                Button { TrashService.reveal(path) } label: {
                    Image(systemName: "arrow.up.forward.app")
                }
                .buttonStyle(.plain).foregroundStyle(Palette.inkSoft)
                .help("Show in Finder").accessibilityLabel("Show in Finder")
            }
        }
        .padding(.vertical, 9)
        .contextMenu { [onMove] in
            if let actions, let onMove {
                ItemCommands(actions: actions, showsOpen: false, onMove: onMove)
            }
            Button("Copy path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(path, forType: .string)
            }
        }
    }
}

struct ToolRowLink<Content: View>: View {
    let opens: Bool
    let action: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        if opens {
            Button(action: action, label: content).buttonStyle(.plain)
        } else {
            content()
        }
    }
}
