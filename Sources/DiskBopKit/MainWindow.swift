//
//  MainWindow.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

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
                FilesView(model: model, disk: disk)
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
            HStack(spacing: 12) {
                Mascot(size: 46)
                Text("DiskBop")
                    .font(.display(22, .bold))
                    .foregroundStyle(Palette.ink)
            }
            .padding(.horizontal, 18)
            .padding(.top, 22)
            .padding(.bottom, 20)

            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    SidebarItem(
                        title: "Your disks",
                        symbol: "externaldrive.connected.to.line.below",
                        isSelected: model.route == .disks,
                        detail: nil
                    ) { model.select(.disks) }

                    if !model.drawerDisks.isEmpty {
                        SidebarItem(
                            title: "The Drawer",
                            symbol: "archivebox",
                            isSelected: model.route == .drawer,
                            detail: "\(model.drawerDisks.count)"
                        ) { model.select(.drawer) }
                    }

                    ForEach(model.disks) { disk in
                        SidebarItem(
                            title: disk.volume.name,
                            symbol: symbol(for: disk),
                            isSelected: model.route == .disk(disk.identity),
                            detail: detail(for: disk)
                        ) { model.select(.disk(disk.identity)) }
                    }
                }
                .padding(.horizontal, 12)
            }

            Spacer(minLength: 0)
            footer
        }
        .frame(width: 252)
        .background(Palette.sidebar)
    }

    private func symbol(for disk: Disk) -> String {
        switch disk.state {
        case .locked: "lock.fill"
        case .disconnected: "externaldrive.badge.xmark"
        case .updating: "arrow.triangle.2.circlepath"
        default: disk.volume.connection == .internalDisk ? "internaldrive" : "externaldrive"
        }
    }

    private func detail(for disk: Disk) -> String? {
        guard let capacity = disk.capacity, disk.volume.isMounted else { return nil }
        return ByteText.short(capacity.available)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider().overlay(Palette.cardEdge)
            HStack(spacing: 9) {
                Image(systemName: "lock.shield")
                    .foregroundStyle(Palette.accent)
                // True, and worth saying: DiskBop has no network code at all.
                Text("Private. On your Mac.")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.inkSoft)
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 18)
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
                    .frame(width: 20)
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
            .foregroundStyle(isSelected ? Palette.accent : Palette.ink)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? Palette.accentSoft : (isHovering ? Palette.card.opacity(0.7) : .clear))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}
