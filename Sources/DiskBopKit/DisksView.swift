//
//  DisksView.swift
//  DiskBop
//

import SwiftUI

/// The screen DiskBop opens on: every disk it knows about, with the state each
/// one is in.
struct DisksView: View {

    let model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                if model.disks.isEmpty {
                    empty
                } else {
                    let volumes = model.disks.filter { !$0.isMap }
                    let connected = volumes.filter { $0.volume.isMounted }
                    let unavailable = volumes.filter { !$0.volume.isMounted }
                    if !connected.isEmpty { grid(connected) }
                    StorageBreakdown(model: model, disks: volumes.filter {
                        $0.volume.isMounted && $0.inventory != nil
                    })
                    if !unavailable.isEmpty {
                        Text("Other disks").font(.display(16)).padding(.top, 8)
                        grid(unavailable)
                    }
                    // Maps are somebody else's disks, as files. They sit under
                    // their own heading so nothing on this screen is ever
                    // mistaken for a disk that is actually here.
                    let maps = model.disks.filter(\.isMap)
                    if !maps.isEmpty {
                        Text("Disk maps")
                            .font(.display(17, .semibold))
                            .foregroundStyle(Palette.ink)
                        grid(maps)
                    }
                }
            }
            .padding(22)
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            Text("Disk usage")
                .font(.display(21))
                .foregroundStyle(Palette.ink)
            Spacer()
            Button("Open map…") {
                if let map = DiskMapService.open() { model.adopt(map) }
            }
            .buttonStyle(.bopQuiet)
            .help("Look through a disk map somebody sent you.")
            RefreshButton(model: model)
        }
    }

    private func grid(_ disks: [Disk]) -> some View {
        DiskGrid(model: model, disks: disks, singleColumn: true) { disk, isFocused, open in
            DiskCard(
                model: model,
                disk: disk,
                isFocused: isFocused,
                onOpen: open
            )
        }
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Text("No disks yet")
                .font(.display(17, .semibold))
                .foregroundStyle(Palette.ink)
            Text("Connect a disk, or give DiskBop a folder to look through.")
                .font(.system(size: 13))
                .foregroundStyle(Palette.inkSoft)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
        .background { CardBackground() }
    }
}

/// Refreshes what is on screen now. Capacity only: asking every disk for its
/// file list because someone pressed a button is how a utility earns a
/// reputation for waking disks up.
private struct RefreshButton: View {
    let model: AppModel
    @State private var isWorking = false

    var body: some View {
        Button {
            isWorking = true
            Task {
                await model.refreshVolumes(readCapacity: true)
                isWorking = false
            }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "arrow.clockwise")
                    .rotationEffect(.degrees(isWorking ? 360 : 0))
                    .animation(
                        isWorking
                            ? .linear(duration: 0.9).repeatForever(autoreverses: false)
                            : .default,
                        value: isWorking
                    )
                Text("Check space")
            }
        }
        .buttonStyle(.bopSoft)
        .disabled(isWorking)
        .help("Reads how much room each connected disk has left.")
    }
}
