//
//  DuplicatesView.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

/// Files that are the same file twice.
///
/// The screen says what it is about to read before it reads anything, and it
/// reads nothing until the button is pressed. Afterwards it says what it read.
/// Every other screen in DiskBop works from names, sizes and dates; this one
/// cannot, and the difference is stated rather than glossed over.
struct DuplicatesView: View {

    let model: AppModel
    let disk: Disk
    let inventory: Inventory

    /// What a pass would read, worked out when the location changes rather
    /// than while the screen is being drawn.
    @State private var work = DuplicateWork()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(Palette.cardEdge)
            content
        }
        .task(id: workKey) { work = model.duplicateWork(for: disk) }
    }

    /// A different disk, a different folder, or a disk that has been read
    /// again: all of them change what there is to compare.
    private var workKey: String {
        "\(disk.identity.rawValue)-\(model.query.scope)-\(disk.inventory?.count ?? 0)"
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(headline)
                    .font(.display(15, .semibold))
                    .foregroundStyle(Palette.ink)
                Spacer(minLength: 12)
                if disk.duplicateProgress != nil {
                    Button("Stop") { model.stopFindingDuplicates() }
                        .buttonStyle(.bopQuiet)
                } else {
                    Button(disk.duplicates == nil ? "Find duplicates" : "Look again") {
                        Task { await model.findDuplicates(on: disk) }
                    }
                    .buttonStyle(disk.duplicates == nil ? .bopFilled : .bopQuiet)
                    .disabled(!model.canFindDuplicates(on: disk) || work.files == 0)
                }
            }
            Text(explanation)
                .font(.system(size: 12))
                .foregroundStyle(Palette.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
            if model.duplicatesAreStale(on: disk) {
                Text("These files have changed since this was worked out. Look again.")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.warning)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
    }

    private var headline: String {
        if let progress = disk.duplicateProgress { return progress.sentence }
        guard let report = disk.duplicates else {
            return work.files == 0
                ? "Nothing here could be a duplicate"
                : "\(work.files.formatted()) files are the same size as another"
        }
        guard !report.isEmpty else { return "No two files here are the same file" }
        // "Twice" is wrong the moment a group has three copies in it, and
        // groups of three are the ordinary case for an installer somebody
        // downloaded more than once.
        return "\(ByteText.short(report.recoverable)) in files you have more than once"
    }

    /// What it will read, or what it read. Said in both directions, because
    /// this is the one screen that opens files.
    private var explanation: String {
        if let progress = disk.duplicateProgress {
            return "Read \(ByteText.short(progress.bytesRead)) so far. "
                + "Nothing is being changed, and nothing is chosen for review."
        }
        guard let report = disk.duplicates else {
            guard work.files > 0 else {
                return "Two files of different sizes cannot be the same file, and every size "
                    + "here is its own. DiskBop worked that out from the index without "
                    + "opening anything."
            }
            return "DiskBop will read the first and last 64 KiB of each of them — about "
                + "\(ByteText.short(work.bytes)) — and, only where those still match, the "
                + "whole file. It keeps no copy of what it reads and changes nothing."
        }
        var parts: [String] = []
        if report.duplicateFiles > 0 {
            parts.append("\(Count.items(report.duplicateFiles)) could go, keeping one of each.")
        }
        parts.append("\(report.filesRead.formatted()) files were read in full, "
            + "\(ByteText.short(report.bytesRead)) altogether.")
        if report.skippedCloudOnly > 0 {
            parts.append("\(report.skippedCloudOnly.formatted()) only in iCloud were not read, "
                + "because reading one would download it.")
        }
        if report.unreadable > 0 {
            parts.append("\(report.unreadable.formatted()) could not be read.")
        }
        if report.wasStopped { parts.append("Stopped before the end.") }
        return parts.joined(separator: " ")
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if !model.canFindDuplicates(on: disk) {
            message(
                disk.isMap ? "A disk map has no files to read" : "This disk isn't here",
                detail: disk.isMap
                    ? "A map lists what was on somebody else's disk. Telling two of their "
                        + "files apart would mean reading files that are not on this Mac."
                    : "Plug it in to compare what is on it."
            )
        } else if let report = disk.duplicates, !report.isEmpty {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(report.groups) { group in
                        DuplicateGroupCard(
                            model: model,
                            disk: disk,
                            inventory: inventory,
                            group: group
                        )
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
            }
        } else if disk.duplicates != nil {
            message(
                "No two files here are the same file",
                detail: "Every file DiskBop read differs from every other one it read."
            )
        } else {
            message(
                "Nothing has been read yet",
                detail: "Press Find duplicates and DiskBop will compare the files that "
                    + "could possibly match."
            )
        }
    }

    private func message(_ title: String, detail: String) -> some View {
        VStack(spacing: 10) {
            Mascot(size: 72)
            Text(title)
                .font(.display(16, .semibold))
                .foregroundStyle(Palette.ink)
            Text(detail)
                .font(.system(size: 13))
                .foregroundStyle(Palette.inkSoft)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }
}

/// One set of identical files.
///
/// Which copy to keep is the whole decision and DiskBop does not make it:
/// every row has a **Keep this one** button that chooses the *others* for
/// review, and nothing is ticked until somebody does that.
private struct DuplicateGroupCard: View {

    let model: AppModel
    let disk: Disk
    let inventory: Inventory
    let group: Duplicates.Group

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(group.count) copies of \(ByteText.short(group.bytes))")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                Spacer(minLength: 8)
                Text(saving)
                    .font(.system(size: 12))
                    .foregroundStyle(group.recoverable > 0 ? Palette.accent : Palette.inkFaint)
            }
            if group.recoverable == 0 {
                Text("These share one set of bytes — a duplicate made in Finder, or a second "
                    + "name for the same file. Removing one frees nothing while the other is "
                    + "still there.")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(group.nodes, id: \.self) { node in
                row(node)
            }
        }
        .padding(14)
        .background { CardBackground(radius: 12) }
    }

    private var saving: String {
        group.recoverable > 0
            ? "Keeping one frees \(ByteText.short(group.recoverable))"
            : "Frees nothing"
    }

    private func row(_ node: Int32) -> some View {
        let at = Int(node)
        let isChosen = model.review.contains(node: node, in: inventory)
        return HStack(spacing: 10) {
            Toggle("", isOn: Binding(
                get: { isChosen },
                set: { _ in model.review.toggle(node: node, in: inventory) }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()
            .help("Add to the review list. Nothing is moved until you say so.")

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(inventory.name(of: at))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                    if group.sharingStorage.contains(node) {
                        Text("shares its storage")
                            .font(.system(size: 10))
                            .foregroundStyle(Palette.warning)
                    }
                }
                Text(inventory.path(of: at))
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.inkFaint)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Text(inventory.modifiedDate(of: at).map {
                $0.formatted(date: .abbreviated, time: .omitted)
            } ?? "Unknown date")
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(Palette.inkFaint)

            Button("Keep this one") {
                model.chooseOthers(in: group, keeping: node, on: disk)
            }
            .buttonStyle(.bopQuiet)
            .help("Chooses the other copies for review. This one is left alone.")

            Button {
                TrashService.reveal(inventory.path(of: at))
            } label: {
                Image(systemName: "arrow.up.forward.app").foregroundStyle(Palette.inkFaint)
            }
            .buttonStyle(.plain)
            .help("Show in Finder")
        }
        .padding(.vertical, 4)
    }
}
