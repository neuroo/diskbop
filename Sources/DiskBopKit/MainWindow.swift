//
//  MainWindow.swift
//  DiskBop
//

import SwiftUI

struct MainWindow: View {

    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 0) {
            Sidebar(model: model)
            Divider().overlay(Palette.cardEdge)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background { WindowBackground() }
        .frame(minWidth: 900, minHeight: 620)
        .onAppear {
            model.showWindow = { MainWindowScene.show(using: openWindow) }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.route {
        case .disks:
            DisksView(model: model)
        case .drawer:
            DrawerView(model: model)
        case .disk:
            if let disk = model.selectedDisk {
                FilesView(model: model, disk: disk).id(disk.identity)
            } else {
                // The disk was unplugged while its files were on screen.
                DisksView(model: model)
            }
        }
    }
}

private struct Sidebar: View {

    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("DiskBop")
                .font(.display(15))
                .foregroundStyle(Palette.ink)
                .padding(.horizontal, 18)
                .padding(.vertical, 18)

            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    SidebarItem(
                        title: "Overview",
                        symbol: "externaldrive.connected.to.line.below",
                        isSelected: model.route == .disks,
                        detail: nil
                    ) { model.select(.disks) }

                    if let disk = model.toolDisk {
                        SidebarItem(
                            title: "AI & coding",
                            symbol: "chevron.left.forwardslash.chevron.right",
                            isSelected: model.tab == .tools && model.selectedDisk != nil,
                            detail: nil
                        ) { model.showTools(on: disk) }
                    }

                    if !model.drawerDisks.isEmpty {
                        SidebarItem(
                            title: "Disk library",
                            symbol: "archivebox",
                            isSelected: model.route == .drawer,
                            detail: "\(model.drawerDisks.count)"
                        ) { model.select(.drawer) }
                    }

                    if !model.disks.isEmpty {
                        Text("Locations")
                            .font(.display(11))
                            .foregroundStyle(Palette.inkFaint)
                            .padding(.leading, 9)
                            .padding(.top, 20)
                            .padding(.bottom, 3)
                    }
                    ForEach(model.disks) { disk in
                        HStack(spacing: 0) {
                            diskItem(disk)
                            EjectButton(model: model, disk: disk)
                        }
                    }
                }
                .padding(.horizontal, 8)
            }

            Spacer(minLength: 0)
        }
        .frame(width: 194)
        .background(Palette.sidebar)
    }

    private func diskItem(_ disk: Disk) -> some View {
        SidebarItem(
            title: disk.volume.name,
            symbol: symbol(for: disk),
            isSelected: model.route == .disk(disk.identity) && model.tab != .tools,
            detail: nil
        ) {
            model.exploreDisk(disk)
        }
    }

    private func symbol(for disk: Disk) -> String {
        switch disk.state {
        case .locked: "lock.fill"
        case .disconnected: "externaldrive.badge.xmark"
        case .updating: "arrow.triangle.2.circlepath"
        default: disk.volume.connection == .internalDisk ? "internaldrive" : "externaldrive"
        }
    }
}

private struct SidebarItem: View {
    let title: String
    let symbol: String
    let isSelected: Bool
    let detail: String?
    var action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 13))
                    .frame(width: 18)
                    .foregroundStyle(isSelected ? Palette.accent : Palette.inkSoft)
                Text(title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let detail {
                    Text(detail)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(Palette.inkFaint)
                }
            }
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? Palette.ink.opacity(0.08)
                        : (isHovering ? Palette.card.opacity(0.7) : .clear))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}
