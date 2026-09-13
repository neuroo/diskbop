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
        return watched.isEmpty ? model.disks : watched
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Mascot(size: 30)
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
            } else {
                ForEach(shown) { disk in
                    row(disk)
                }
            }

            Divider().padding(.vertical, 6)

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
            for disk in shown where disk.volume.isMounted {
                let age = disk.capacity.map { Date().timeIntervalSince($0.readAt) } ?? .infinity
                if age > 15 { await model.refreshCapacity(of: disk) }
            }
        }
    }

    private func row(_ disk: Disk) -> some View {
        HStack(spacing: 10) {
            StatusDot(color: disk.state == .watching ? Palette.live : Palette.resting)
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
                .monospacedDigit()
                .foregroundStyle(disk.volume.isMounted ? Palette.ink : Palette.inkFaint)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }

    private func freshness(_ disk: Disk) -> String {
        switch disk.state {
        case .locked: "Locked"
        case .disconnected: "Disconnected"
        case .needsAccess: "Not checked yet"
        default: disk.spaceFreshness ?? ""
        }
    }
}
