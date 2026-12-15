//
//  ToolFilePicker.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

struct ToolFilePicker: View {
    let model: AppModel
    let disk: Disk
    let inventory: Inventory
    let children: ChildIndex
    let source: Source

    enum Source {
        case folder(ToolStorage.Location, String)
        case all(ToolStorage.Report)

        var title: String {
            switch self {
            case let .folder(location, tool): "\(tool) · \(location.kind.rawValue)"
            case .all: "Old caches and logs"
            }
        }

        func path(in inventory: Inventory) -> String {
            switch self {
            case let .folder(location, _): inventory.path(of: Int(location.node))
            case .all: inventory.rootPath
            }
        }

        var caution: String {
            switch self {
            case let .folder(location, tool): "Quit \(tool) before moving files. \(location.kind.summary)"
            case .all: "Quit the listed apps first. Caches can rebuild and logs may help diagnose problems."
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @State private var days = 30
    @State private var page: ToolStorage.Review?
    @State private var loadingMore = false
    @State private var marked: Set<Int32> = []
    @State private var changed = false
    @State private var cursors: [Int32] = []
    @State private var opened = Date()
    nonisolated static let pageSize = 100

    private struct Request: Equatable {
        let days: Int
        let cursor: Int32?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if let page {
                if page.nodes.isEmpty {
                    EmptyState(
                        title: "No eligible files",
                        detail: "Only local files with known dates are listed. "
                            + "Databases, linked files and settings are excluded.",
                        symbol: "checkmark.circle"
                    )
                } else {
                    list(page).disabled(loadingMore)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            if changed {
                Text("Some files changed. Close this list and review the current scan.")
                    .foregroundStyle(Palette.warning).padding(.horizontal, 16).padding(.top, 8)
            }
            footer
        }
        .frame(width: 640, height: 525)
        .background(Palette.surface)
        .onChange(of: days) {
            marked.removeAll()
            page = nil
            cursors.removeAll()
        }
        .onChange(of: cursors.count) { page = nil }
        .task(id: Request(days: days, cursor: cursors.last)) {
            loadingMore = true
            guard let date = Calendar.current.date(byAdding: .day, value: -days, to: opened) else { return }
            let matches = await Self.eligible(
                source, in: inventory, children: children, before: date, after: cursors.last
            )
            guard !Task.isCancelled else { return }
            page = matches
            loadingMore = false
        }
    }

    nonisolated private static func eligible(
        _ source: Source,
        in inventory: Inventory,
        children: ChildIndex,
        before date: Date,
        after cursor: Int32?
    ) async -> ToolStorage.Review {
        switch source {
        case let .folder(location, _):
            ToolStorage.review(
                at: location, in: inventory, children: children, before: date, limit: pageSize, after: cursor
            )
        case let .all(report):
            ToolStorage.review(
                across: report,
                in: inventory,
                children: children,
                before: date,
                limit: pageSize,
                after: cursor
            )
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(source.title).font(.display(18)).lineLimit(1).truncationMode(.middle)
            Text(source.path(in: inventory)).lineLimit(1).truncationMode(.middle)
                .textSelection(.enabled).font(.system(size: 12)).foregroundStyle(Palette.inkSoft)
            Text(source.caution)
                .foregroundStyle(Palette.inkSoft)
            HStack {
                Picker("Last changed", selection: $days) {
                    ForEach([7, 30, 90, 180, 365], id: \.self) { days in
                        Text("Over \(days) days ago").tag(days)
                    }
                }
                .fixedSize()
                Spacer()
                if let page, !page.nodes.isEmpty {
                    if marked.isEmpty {
                        let batch = page.nodes.filter { !model.review.contains(node: $0, in: inventory) }
                        let all = batch.count == page.count
                        Button("Select \(all ? "all" : "page") (\(batch.count))") { marked = Set(batch) }
                            .disabled(batch.isEmpty || loadingMore)
                            .buttonStyle(.link)
                            .help("Select eligible files on this page. You can uncheck any item.")
                    } else {
                        Button("Clear selection") { marked.removeAll() }.buttonStyle(.link)
                    }
                    Divider().frame(height: 13)
                    Text("\(Count.items(page.count)) · \(ByteText.short(page.bytes))")
                        .foregroundStyle(Palette.inkSoft)
                }
            }
        }
        .padding(18)
    }

    private func list(_ page: ToolStorage.Review) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(page.nodes, id: \.self) { node in
                    let index = Int(node)
                    let path = inventory.path(of: index)
                    let chosen = model.review.contains(node: node, in: inventory)
                    Button {
                        if !marked.insert(node).inserted { marked.remove(node) }
                    } label: {
                        HStack(spacing: 10) {
                            let selected = marked.contains(node) || chosen
                            Image(systemName: selected ? "checkmark.square.fill" : "square")
                                .foregroundStyle(Palette.accent)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    if let owner = page.tool(for: node, in: inventory) {
                                        Text(owner).foregroundStyle(Palette.inkSoft)
                                    }
                                    Text(inventory.name(of: index))
                                }
                                .lineLimit(1).truncationMode(.middle)
                                Text(path).font(.system(size: 11)).lineLimit(1).truncationMode(.head)
                                    .foregroundStyle(Palette.inkSoft)
                            }
                            Spacer(minLength: 12)
                            let date = inventory.modifiedDate(of: index)
                            Text(date?.formatted(date: .abbreviated, time: .omitted) ?? "")
                                .font(.system(size: 12)).foregroundStyle(Palette.inkSoft)
                            Text(ByteText.short(inventory.allocatedSize[index])).monospacedDigit()
                                .frame(width: 86, alignment: .trailing)
                        }
                        .padding(.vertical, 9)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(chosen)
                    .accessibilityValue(marked.contains(node) || chosen ? "Selected" : "Not selected")
                    .help(path)
                    Divider()
                }
            }.padding(.horizontal, 18)
        }
        .id(cursors.count)
    }

    private func paging(_ page: ToolStorage.Review) -> some View {
        HStack(spacing: 12) {
            Button { _ = cursors.popLast() } label: { Image(systemName: "chevron.left") }
                .disabled(cursors.isEmpty)
                .accessibilityLabel("Previous page")
            let offset = cursors.count * Self.pageSize
            Text("\(offset + 1)–\(offset + page.nodes.count)").monospacedDigit()
            Button {
                if let last = page.nodes.last { cursors.append(last) }
            } label: { Image(systemName: "chevron.right") }
                .disabled(!page.hasMore)
                .accessibilityLabel("Next page")
        }
        .buttonStyle(.plain)
        .disabled(loadingMore || !marked.isEmpty)
        .help(marked.isEmpty ? "Change page" : "Add or clear the selection before changing pages")
    }

    private func add(_ page: ToolStorage.Review) -> Bool {
        guard model.addToolFiles(marked, from: page, in: inventory, on: disk) else {
            changed = true
            return false
        }
        marked.removeAll()
        return true
    }

    private var footer: some View {
        HStack {
            let bytes = marked.reduce(Int64(0)) { $0 + inventory.allocatedSize[Int($1)] }
            Text("\(marked.count) selected · \(ByteText.short(bytes))").monospacedDigit()
            Spacer()
            if let page, page.count > Self.pageSize {
                paging(page)
                Spacer()
            }
            Button("Cancel") { dismiss() }.buttonStyle(.bopQuiet).keyboardShortcut(.cancelAction)
            if let page, page.hasMore, !marked.isEmpty {
                Button("Add & next") {
                    if let last = page.nodes.last, add(page) { cursors.append(last) }
                }
                .disabled(loadingMore || !disk.allowsFileChanges || changed)
                .buttonStyle(.bopSoft)
            }
            Button("Add to review") {
                if let page, add(page) { dismiss() }
            }
            .disabled(marked.isEmpty || page == nil || loadingMore || !disk.allowsFileChanges || changed)
            .buttonStyle(.bopFilled)
        }.padding(16)
    }
}

extension AppModel {
    func addToolFiles(
        _ nodes: Set<Int32>, from page: ToolStorage.Review, in original: Inventory, on disk: Disk
    ) -> Bool {
        guard disk.allowsFileChanges, selectedDisk === disk, let current = disk.inventory,
              ToolStorage.unchanged(nodes, from: page, since: original, in: current) else { return false }
        var items = ReviewSelection.items(for: Array(nodes), in: current)
        guard items.count == nodes.count, !items.contains(where: { $0.isDirectory }) else { return false }
        for index in items.indices { items[index].needsLocalFile = true }
        review.add(items)
        return true
    }
}
