//
//  StorageSettings.swift
//  DiskBop
//

import AppKit
import SwiftUI
import DiskBopCore

/// What DiskBop itself is taking up, per disk, with a way to get it back.
///
/// An app that indexes disks and then keeps hundreds of megabytes of its own
/// without saying so is doing the thing it exists to help with. The figures
/// here are read from the files, not estimated, and every one of them can be
/// deleted from this pane.
struct StorageSettings: View {

    let model: AppModel
    @State private var entries: [Entry] = []
    @State private var isWorking = false
    @State private var pending: Entry?
    @State private var confirmHistory = false

    struct Entry: Identifiable, Sendable {
        let identity: VolumeIdentity
        let name: String
        let index: Int64
        let history: Int64
        var id: VolumeIdentity { identity }
        var total: Int64 { index + history }
    }

    private var total: Int64 { entries.reduce(0) { $0 + $1.total } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if entries.isEmpty {
                    Text("DiskBop is not keeping anything yet.")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.inkFaint)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background { CardBackground(radius: 12) }
                } else {
                    VStack(spacing: 0) {
                        ForEach(entries) { entry in
                            row(entry)
                            if entry.id != entries.last?.id {
                                Divider().overlay(Palette.cardEdge).padding(.horizontal, 14)
                            }
                        }
                    }
                    .background { CardBackground(radius: 12) }
                }
                actions
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background { WindowBackground() }
        .task { await reload() }
        .confirmationDialog(
            "Forget \(pending?.name ?? "this disk")?",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            presenting: pending
        ) { entry in
            Button("Forget disk", role: .destructive) {
                model.forgetStoredData(for: entry.identity)
                pending = nil
                Task {
                    await model.refreshVolumes(readCapacity: false)
                    await reload()
                }
            }
        } message: { _ in
            Text("This stops watching and clears the saved file list, history, pins and folder access. "
                + "Files on the disk stay in place.")
        }
        .confirmationDialog("Forget all history?", isPresented: $confirmHistory) {
            Button("Forget history", role: .destructive) {
                model.forgetAllHistory()
                Task { await reload() }
            }
        } message: {
            Text("This clears all daily snapshots, pins and recent changes. File lists stay available.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("DiskBop is keeping \(ByteText.short(total))")
                .font(.display(15, .semibold))
                .foregroundStyle(Palette.ink)
            Text("A file list makes opening a disk instant and lets an unplugged one still be "
                + "searched. A history is what lets DiskBop say what grew.")
                .font(.system(size: 11))
                .foregroundStyle(Palette.inkFaint)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(_ entry: Entry) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.ink)
                Text("File list \(ByteText.short(entry.index)) · "
                    + "History \(ByteText.short(entry.history))")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkFaint)
            }
            Spacer(minLength: 8)
            Text(ByteText.short(entry.total))
                .font(.system(size: 13))
                .monospacedDigit()
                .foregroundStyle(Palette.inkSoft)
            Button("Forget…") { pending = entry }
                .buttonStyle(.bopQuiet)
        }
        .padding(14)
    }

    private var actions: some View {
        HStack(spacing: 10) {
            Button("Show in Finder") {
                guard let folder = AppSupport.directory() else { return }
                NSWorkspace.shared.activateFileViewerSelecting([folder])
            }
            .buttonStyle(.bopQuiet)
            Spacer()
            Button("Forget all history…") { confirmHistory = true }
            .buttonStyle(.bopQuiet)
            .disabled(isWorking || entries.allSatisfy { $0.history == 0 })
        }
    }

    /// Reads the sizes off the files rather than estimating them.
    private func reload() async {
        isWorking = true
        let disks = model.disks.filter { !$0.isMap && !$0.volume.isEncrypted }
        let info = disks.map { ($0.identity, $0.volume.name) }
        entries = await Self.read(info)
        isWorking = false
    }

    nonisolated private static func read(_ disks: [(VolumeIdentity, String)]) async -> [Entry] {
        var found: [Entry] = []
        for (identity, name) in disks {
            let index = StoredState.files(for: identity).reduce(Int64(0)) {
                $0 + HistoryStore.size(ofTreeAt: $1)
            }
            let history = HistoryStore.size(of: identity)
            guard index + history > 0 else { continue }
            found.append(Entry(identity: identity, name: name, index: index, history: history))
        }
        return found.sorted { $0.total > $1.total }
    }
}
