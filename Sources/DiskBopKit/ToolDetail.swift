//
//  ToolDetail.swift
//  DiskBop
//

import AppKit
import SwiftUI
import DiskBopCore

struct ToolDetail: View {
    let model: AppModel
    let disk: Disk
    let tool: ToolStorage.Tool
    let generation: UInt64
    let revision: UInt64
    let home: String
    let canReveal: Bool
    let onExplore: (ToolFileSearch) -> Void
    let canReview: Bool
    let onOpen: (ToolStorage.Location, Bool) -> Void
    @State private var filter: ToolStorage.Kind?
    @State private var offset = 0
    private let limit = 100

    private var selected: ToolStorage.Kind? {
        guard let filter, tool.counts[filter] != nil else { return tool.kind }
        return filter
    }

    private var total: Int { selected.flatMap { tool.counts[$0] } ?? tool.locations.count }

    private var start: Int { offset < total ? offset : 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(tool.name).font(.display(17)).lineLimit(2)
                let bytes = selected.flatMap { tool.totals[$0] } ?? tool.bytes
                Text(ByteText.short(bytes)).foregroundStyle(Palette.inkSoft).monospacedDigit().fixedSize()
                Spacer()
                if tool.kind == nil {
                    Menu(selected?.rawValue ?? "All data") {
                        Button("All data") { filter = nil }
                        Divider()
                        ForEach(ToolStorage.Kind.allCases, id: \.self) { kind in
                            if tool.counts[kind] != nil {
                                Button(kind.rawValue) { filter = kind }
                            }
                        }
                    }
                    .frame(maxWidth: 150)
                }
                Button {
                    let owner = tool.kind == nil ? tool.name : nil
                    onExplore(ToolFileSearch(scope: .nested, owner: owner, kind: selected))
                } label: { Image(systemName: "doc.text.magnifyingglass") }
                    .disabled(disk.inventory?.revision != revision)
                    .help("Find files in this group").accessibilityLabel("Find files in this group")
            }
            .padding(.horizontal, 18).padding(.vertical, 14)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(tool.page(kind: selected, start: start, limit: limit)) { item in
                        location(item, reservesReview: canReview && tool.canReview)
                        Divider()
                    }
                }.padding(.horizontal, 18)
            }
            .id(start)
            .onChange(of: selected) { offset = 0 }
            Divider()
            if total > limit { pages }
            Text(selected?.summary
                ?? "Right-click for file actions. Bulk review includes only old caches and logs.")
                .font(.system(size: 12)).foregroundStyle(Palette.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
                .padding(14)
        }
    }

    private var pages: some View {
        HStack {
            Button("Previous") { offset = max(0, start - limit) }.disabled(start == 0)
            Text("\(start + 1)–\(min(total, start + limit)) of \(total) locations")
                .monospacedDigit().foregroundStyle(Palette.inkSoft)
            Button("Next") { offset = start + limit }.disabled(start + limit >= total)
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
    }

    @ViewBuilder private func location(_ item: ToolStorage.Location, reservesReview: Bool) -> some View {
        if let inventory = disk.inventory, inventory.generation == generation,
           item.node > 0, Int(item.node) < inventory.count {
            row(item, in: inventory, reservesReview: reservesReview)
                .disabled(inventory.revision != revision)
        }
    }

    private func row(
        _ item: ToolStorage.Location, in inventory: Inventory, reservesReview: Bool
    ) -> some View {
        let node = Int(item.node)
        let actions = inventory.revision == revision ? ItemActions(model, disk, inventory, item.node) : nil
        let path = inventory.path(of: node)
        let short = path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
        let opens = InventoryQuery.isNavigable(item.node, in: inventory)
        return HStack(spacing: 8) {
            ToolRowLink(opens: opens, action: { onOpen(item, false) }, content: {
                HStack(spacing: 10) {
                    Image(systemName: opens ? "folder" : "doc")
                        .foregroundStyle(opens ? Palette.accent : Palette.inkSoft).frame(width: 17)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(tool.kind == nil ? item.kind.rawValue : item.owner).font(.display(13, .medium))
                            .lineLimit(1).truncationMode(.tail)
                        Text(short).font(.system(size: 11.5)).foregroundStyle(Palette.inkSoft)
                            .lineLimit(1).truncationMode(.middle).help(path)
                    }
                    Spacer(minLength: 0)
                    Text(ByteText.short(item.bytes)).font(.display(12.5)).monospacedDigit().fixedSize()
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Palette.inkFaint).opacity(opens ? 1 : 0)
                }
                .contentShape(Rectangle())
            })
            .accessibilityHint(opens ? "Explore this folder" : item.kind.summary)
            if reservesReview {
                if item.canReview {
                    Button("Review…") { onOpen(item, true) }
                        .buttonStyle(.bopSoft).fixedSize().frame(width: 84)
                } else {
                    Color.clear.frame(width: 84, height: 1)
                }
            }
            if canReveal, let actions {
                Button(action: actions.reveal) { Image(systemName: "arrow.up.forward.app") }
                    .buttonStyle(.plain).foregroundStyle(Palette.inkSoft)
                    .help("Show in Finder").accessibilityLabel("Show in Finder")
            }
        }
        .contextMenu {
            if opens { Button("Explore Folder") { onOpen(item, false) } }
            if let actions { ItemCommands(actions: actions, showsOpen: false) }
            Button("Copy path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(path, forType: .string)
            }
        }
        .help(item.kind.summary)
        .padding(.vertical, 10)
    }
}
