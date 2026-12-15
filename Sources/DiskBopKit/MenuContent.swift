//
//  MenuContent.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

/// The menu bar popover: how much room each watched disk has, how old that
/// answer is, and a way into the window.
///
/// Opening it reads capacity for connected disks if the last reading is stale.
/// It never starts a file scan: a glance at the menu bar should not spin
/// anybody's disk up.
struct MenuContent: View {

    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    private var shown: [Disk] {
        let watched = model.watchedDisks
        return watched.isEmpty ? model.disks : model.disks.filter { $0.isWatching || $0.canEject }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "internaldrive").foregroundStyle(Palette.inkSoft)
                Text("DiskBop")
                    .font(.display(15, .bold))
                    .foregroundStyle(Palette.ink)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 10)

            if shown.isEmpty {
                Text("No disks yet.")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.inkSoft)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
            } else if shown.count > 6 {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(shown) { disk in row(disk) }
                    }
                }
                .frame(height: 284)
            } else {
                ForEach(shown) { disk in row(disk) }
            }

            Divider().padding(.vertical, 6)

            if let disk = model.toolDisk {
                toolShortcut(on: disk)
            }

            Button {
                model.showWindow = { MainWindowScene.show(using: openWindow) }
                MainWindowScene.show(using: openWindow)
            } label: {
                Label("Open DiskBop", systemImage: "square.grid.2x2")
                    .font(.system(size: 13))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
            .padding(.vertical, 5)

            SettingsLink {
                Label("Settings…", systemImage: "gearshape")
                    .font(.system(size: 13))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
            .padding(.top, 2)

            Button {
                AboutWindowScene.show(using: openWindow)
            } label: {
                Label("About DiskBop", systemImage: "info.circle")
                    .font(.system(size: 13))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
            .padding(.top, 2)

            Button {
                NSApp.terminate(nil)
            } label: {
                Label("Quit DiskBop", systemImage: "power")
                    .font(.system(size: 13))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
            .padding(.top, 2)
            .padding(.bottom, 12)
        }
        .frame(width: 300)
        .task {
            // Only a capacity reading, and only if the one on screen is old.
            let stale = shown.filter { disk in
                let age = disk.capacity.map { Date().timeIntervalSince($0.readAt) } ?? .infinity
                return disk.volume.isMounted && age > 15
            }
            await model.refreshCapacities(of: stale)
        }
    }

    private func toolShortcut(on disk: Disk) -> some View {
        Button {
            model.showTools(on: disk)
            model.showWindow = { MainWindowScene.show(using: openWindow) }
            MainWindowScene.show(using: openWindow)
        } label: {
            HStack(spacing: 8) {
                Label("AI & coding", systemImage: "chevron.left.forwardslash.chevron.right")
                Spacer(minLength: 0)
                if let estimate = disk.toolEstimate, estimate.bytes > 0 {
                    let prefix = estimate.partial ? "≥ " : ""
                    Text(prefix + ByteText.short(estimate.bytes))
                        .monospacedDigit().foregroundStyle(Palette.inkSoft)
                }
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Palette.inkFaint)
            }
            .font(.system(size: 13))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("See AI & coding data on \(disk.volume.name)")
        .accessibilityHint("Show tool storage on \(disk.volume.name)")
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
    }

    private func row(_ disk: Disk) -> some View {
        HStack(spacing: 10) {
            StatusDot(color: disk.state == .watching || disk.state == .capacityOnly
                ? Palette.live : Palette.resting)
            VStack(alignment: .leading, spacing: 1) {
                Text(disk.volume.name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                Text(freshness(disk))
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkFaint)
                    .lineLimit(1)
                if let sentence = disk.weatherSentence {
                    Text(sentence)
                        .font(.system(size: 11))
                        .foregroundStyle(
                            disk.weather.band == .fillingFast ? Palette.warning : Palette.inkFaint
                        )
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Text(disk.capacity.map { ByteText.short($0.available) } ?? "—")
                .font(.display(13, .semibold))
                .fixedSize()
                .accessibilityLabel("Available space")
                .monospacedDigit()
                .foregroundStyle(disk.volume.isMounted ? Palette.ink : Palette.inkFaint)
            EjectButton(model: model, disk: disk)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }

    private func lowAge(_ disk: Disk) -> String {
        disk.capacity.map { Freshness(since: $0.readAt).phrase } ?? "Not checked"
    }

    private func freshness(_ disk: Disk) -> String {
        switch disk.state {
        case .locked: "Locked"
        case .disconnected: "Disconnected"
        default:
            if let freshness = disk.spaceFreshness {
                disk.capacity?.isLow == true && !disk.volume.isTemporaryImage
                    ? "Low space · \(lowAge(disk))" : freshness
            } else {
                "Not checked yet"
            }
        }
    }
}
