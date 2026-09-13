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
            VStack(alignment: .leading, spacing: 22) {
                header
                if model.disks.isEmpty {
                    empty
                } else {
                    grid(model.disks.filter { !$0.isMap })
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
                footnote
            }
            .padding(28)
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            // Bopping the mascot here checks every connected disk.
            BopButton(size: 64, face: model.mascotFace) {
                Task { await model.refreshCapacities(includingExternal: true) }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Your disks")
                    .font(.display(34, .bold))
                    .foregroundStyle(Palette.ink)
                Text("Space at a glance. A little peace of mind.")
                    .font(.system(size: 15))
                    .foregroundStyle(Palette.inkSoft)
            }
            Spacer()
            Button("Open a disk map…") {
                if let map = DiskMapService.open() { model.adopt(map) }
            }
            .buttonStyle(.bopQuiet)
            .help("Look through a disk map somebody sent you.")
            RefreshButton(model: model)
        }
    }

    private func grid(_ disks: [Disk]) -> some View {
        DiskGrid(model: model, disks: disks) { disk, isFocused, open in
            DiskCard(
                model: model,
                disk: disk,
                isFocused: isFocused,
                onOpen: open,
                onAllow: { model.requestAccess(for: disk, wholeDisk: false) },
                onBop: disk.volume.isMounted && !disk.isMap
                    ? { Task { await model.refreshCapacity(of: disk) } }
                    : nil
            )
        }
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Mascot(size: 88)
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

    /// The one thing everybody misreads about a disk utility, said once,
    /// quietly, where it belongs.
    private var footnote: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "info.circle")
                .foregroundStyle(Palette.inkFaint)
            Text("Space readings are quick. File details update gradually.")
                .font(.system(size: 12))
                .foregroundStyle(Palette.inkFaint)
            Spacer()
        }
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
