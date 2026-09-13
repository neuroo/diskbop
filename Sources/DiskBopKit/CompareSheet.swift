//
//  CompareSheet.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

/// Two disks, side by side.
///
/// Three figures and a sentence saying what they mean. Each one opens that
/// disk's files with the Elsewhere filter set against the other, because the
/// number is only the start of the question — what people want is the list.
struct CompareSheet: View {

    let model: AppModel
    let disk: Disk

    @Environment(\.dismiss) private var dismiss
    @State private var otherIdentity: VolumeIdentity?
    @State private var comparison: Twins.Comparison?
    @State private var isWorking = false

    /// Every other disk with an index worth comparing against.
    private var candidates: [Disk] {
        model.disks.filter { $0.identity != disk.identity && $0.inventory != nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Compare \(disk.volume.name) with…")
                .font(.display(17, .semibold))
                .foregroundStyle(Palette.ink)

            if candidates.isEmpty {
                Text("DiskBop has a file list for only this disk so far. "
                    + "Check another disk's files and they can be compared.")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                picker
                figures
            }

            Text("Matched by name, size and date. A file that was renamed or saved "
                + "again counts as different.")
                .font(.system(size: 11))
                .foregroundStyle(Palette.inkFaint)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.bopFilled)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520)
        .background(Palette.card)
    }

    private var picker: some View {
        Picker("Compare with", selection: $otherIdentity) {
            Text("Choose a disk").tag(VolumeIdentity?.none)
            ForEach(candidates) { other in
                Text(other.volume.name).tag(VolumeIdentity?.some(other.identity))
            }
        }
        .labelsHidden()
        .onChange(of: otherIdentity) { _, identity in
            guard let identity else {
                comparison = nil
                return
            }
            compare(against: identity)
        }
    }

    @ViewBuilder
    private var figures: some View {
        if isWorking {
            Text("Comparing…")
                .font(.system(size: 12))
                .foregroundStyle(Palette.inkSoft)
        } else if let comparison {
            HStack(spacing: 10) {
                figure(comparison.left, label: "Only on \(comparison.left.name)") {
                    open(disk, against: otherIdentity, wanting: .nowhereElse)
                }
                figure(comparison.shared, label: "On both") {
                    open(disk, against: otherIdentity, wanting: .onAnotherDisk)
                }
                figure(comparison.right, label: "Only on \(comparison.right.name)") {
                    guard let other = candidates.first(where: { $0.identity == otherIdentity })
                    else { return }
                    open(other, against: disk.identity, wanting: .nowhereElse)
                }
            }
        }
    }

    private func figure(
        _ side: Twins.Comparison.Side,
        label: String,
        open: @escaping () -> Void
    ) -> some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 4) {
                Text(label)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Palette.inkFaint)
                    .lineLimit(1)
                Text(ByteText.short(side.bytes))
                    .font(.display(17, .bold))
                    .foregroundStyle(Palette.ink)
                Text(Count.items(side.items))
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkSoft)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Palette.surface)
            }
        }
        .buttonStyle(.plain)
    }

    private func compare(against identity: VolumeIdentity) {
        guard let mine = disk.inventory,
              let other = candidates.first(where: { $0.identity == identity }),
              let theirs = other.inventory else { return }
        isWorking = true
        let myName = disk.volume.name
        let theirName = other.volume.name
        Task {
            // Off the main actor: two indexes of three million entries is real
            // work, and the window stays alive while it happens.
            let result = await Task.detached(priority: .userInitiated) {
                Twins.compare(mine, named: myName, with: theirs, named: theirName)
            }.value
            comparison = result
            isWorking = false
        }
    }

    private func open(_ disk: Disk, against other: VolumeIdentity?, wanting: FileQuery.Elsewhere) {
        model.select(.disk(disk.identity))
        var query = FileQuery()
        query.elsewhere = wanting
        model.query = query
        model.runQuery()
        dismiss()
    }
}
