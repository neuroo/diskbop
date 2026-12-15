//
//  ReviewSheet.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

/// The last screen before anything moves.
///
/// It shows every chosen item with its full location — including the ones the
/// current filter is hiding, because moving a file someone can no longer see
/// is the worst thing this app could do. Nothing is pre-ticked, and the only
/// destructive-sounding button says exactly what it does and how many.
struct ReviewSheet: View {

    let model: AppModel
    let disk: Disk
    @Environment(\.dismiss) private var dismiss
    @State private var isWorking = false
    @State private var thumbnails = Thumbnails()
    @State private var check = ReviewCheck.Result()
    @State private var checked: Version?

    private struct Version: Equatable {
        let selection: UInt64
        let scope: UUID
        let inventory: UInt64?
        let twins: [VolumeIdentity]
    }

    private var version: Version {
        Version(
            selection: model.review.revision,
            scope: disk.scopeID,
            inventory: disk.inventory?.revision,
            twins: model.disks.compactMap { $0.twins?.disk }
        )
    }

    private func checkSelection(_ wanted: Version) async {
        guard let inventory = disk.inventory, wanted == version else { return }
        let job = ReviewCheck(
            inventory: inventory,
            children: disk.childIndex,
            identity: disk.identity,
            name: disk.volume.name,
            twins: wanted.twins.isEmpty ? nil : model.twinIndex
        )
        let answer = await job.run(model.review.chosen)
        guard !Task.isCancelled, wanted == version else { return }
        check = answer
        checked = wanted
    }

    private var hidden: [ReviewSelection.Item] {
        guard model.tab != .tools, let inventory = disk.inventory else { return [] }
        return model.review.hiddenFrom(model.results, in: inventory)
    }

    var body: some View {
        let current = version
        VStack(spacing: 0) {
            if let outcome = model.lastOutcome {
                OutcomeView(outcome: outcome) {
                    model.lastOutcome = nil
                    dismiss()
                }
            } else {
                header
                Divider().overlay(Palette.cardEdge)
                list
                Divider().overlay(Palette.cardEdge)
                footer
            }
        }
        .frame(width: 620, height: 560)
        .background { WindowBackground() }
        .task(id: current) { await checkSelection(current) }
        .interactiveDismissDisabled(isWorking)
        .onAppear { thumbnails.setSerial(disk.volume.mediaKind == .rotational) }
        .onChange(of: model.underMemoryPressure) { _, low in if low { thumbnails.clear() } }
        .onDisappear { thumbnails.clear() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Review before moving")
                .font(.display(20, .bold))
                .foregroundStyle(Palette.ink)
            Text("Everything here goes to the Trash, where you can put it back. "
                + "Files in the Trash still take up space until it is emptied.")
                .font(.system(size: 12))
                .foregroundStyle(Palette.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
            if model.tab == .tools {
                Text("Check every path. This list includes anything you chose in other views.")
                    .font(.system(size: 12)).foregroundStyle(Palette.warning)
            } else if !hidden.isEmpty {
                Label(
                    "\(hidden.count) of these \(hidden.count == 1 ? "is" : "are") "
                        + "hidden by the current filters.",
                    systemImage: "eye.slash"
                )
                .font(.system(size: 12))
                .foregroundStyle(Palette.warning)
            }
            // Said once, beside the claims it qualifies, and only when there
            // are any. "Also on your backup drive" is the line most likely to
            // decide this, and what it rests on is two numbers and a name.
            if check.mentionsCopy {
                Text("Where a copy is named below, DiskBop compared names, sizes "
                    + "and dates — never what is inside the files.")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkFaint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(model.review.chosen) { item in
                    HStack(spacing: 12) {
                        // A photo is easier to recognise as a picture than as
                        // a filename, which is the whole reason the Reel
                        // exists.
                        ReviewThumbnail(
                            item: item,
                            thumbnails: thumbnails,
                            canPreview: !model.underMemoryPressure && disk.volume.isMounted
                                && !disk.isMap && disk.accessURL != nil
                        )
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Palette.ink)
                            Text(item.path)
                                .font(.system(size: 11))
                                .foregroundStyle(Palette.inkFaint)
                                .lineLimit(2)
                                .truncationMode(.middle)
                            ForEach(check.cautions[item.path] ?? []) { caution in
                                CautionLine(caution: caution)
                            }
                        }
                        Spacer()
                        Text(ByteText.short(item.allocated))
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(Palette.inkSoft)
                        Button {
                            model.review.remove(item)
                        } label: {
                            Image(systemName: "minus.circle").foregroundStyle(Palette.inkFaint)
                        }
                        .buttonStyle(.plain)
                        .disabled(isWorking)
                        .help("Take this out of the list")
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    Divider().overlay(Palette.cardEdge.opacity(0.6)).padding(.leading, 48)
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(model.review.count) item\(model.review.count == 1 ? "" : "s"), "
                    + ByteText.short(model.review.totalAllocated))
                    .font(.display(13, .semibold))
                    .foregroundStyle(Palette.ink)
                Text(status)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkFaint)
            }
            Spacer()
            Button("Cancel") { dismiss() }
                .buttonStyle(.bopQuiet)
                .disabled(isWorking)
            Button(isWorking ? "Moving…" : "Move \(model.review.count) to Trash") {
                move()
            }
            .buttonStyle(.bopFilled)
            .disabled(!canMove)
        }
        .padding(20)
    }

    private var status: String {
        if checked != version { return "Checking the selection…" }
        if !check.changed.isEmpty { return "Remove changed items before continuing." }
        return "Space is freed when you empty the Trash."
    }

    private var canMove: Bool {
        checked == version && check.changed.isEmpty && !isWorking
            && !model.review.isEmpty && disk.allowsFileChanges
    }

    private func move() {
        guard canMove else { return }
        let approved = version
        isWorking = true
        let items = model.review.chosen
        let scope = disk.scopeID
        Task {
            defer { isWorking = false }
            guard approved == version, disk.scopeID == scope, model.selectedDisk === disk,
                  disk.allowsFileChanges else { return }
            // The same single path everything else moves through, so the
            // review list and a row's own menu cannot behave differently.
            await model.moveToTrash(items)
        }
    }
}

/// One plain sentence about what an item is, or about what would go with it.
///
/// A warning is marked and a note is not, because a screen where everything
/// shouts is a screen where nothing is read.
private struct CautionLine: View {
    let caution: Caution

    var body: some View {
        Label {
            Text(caution.text)
        } icon: {
            Image(systemName: caution.weight == .warning
                ? "exclamationmark.triangle.fill" : "info.circle")
        }
        .font(.system(size: 11))
        .foregroundStyle(caution.weight == .warning ? Palette.warning : Palette.inkSoft)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// What happened, item by item where it went wrong.
private struct OutcomeView: View {
    let outcome: TrashOutcome
    var onDone: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "trash").font(.largeTitle).foregroundStyle(Palette.inkSoft)
            Text(outcome.headline)
                .font(.display(19, .bold))
                .foregroundStyle(Palette.ink)
            Text("Files in the Trash still take up space until it is emptied.")
                .font(.system(size: 12))
                .foregroundStyle(Palette.inkSoft)

            if !outcome.failures.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(outcome.failures) { failure in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(failure.name)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Palette.ink)
                                Text(failure.reason)
                                    .font(.system(size: 11))
                                    .foregroundStyle(Palette.warning)
                                Text(failure.path)
                                    .font(.system(size: 10))
                                    .foregroundStyle(Palette.inkFaint)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background { CardBackground(radius: 10) }
                        }
                    }
                    .padding(.horizontal, 24)
                }
                .frame(maxHeight: 200)
            }

            HStack(spacing: 10) {
                Button("Open Trash") { TrashService.openTrash() }
                    .buttonStyle(.bopSoft)
                Button("Done") { onDone() }
                    .buttonStyle(.bopFilled)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(28)
    }
}

/// The picture beside a row, where there is one to show.
private struct ReviewThumbnail: View {
    let item: ReviewSelection.Item
    let thumbnails: Thumbnails
    let canPreview: Bool

    @State private var image: NSImage?

    private var previewKey: Thumbnails.Key? {
        guard canPreview, isMedia else { return nil }
        return .init(
            path: item.path,
            size: 28,
            fileID: item.fileID,
            modified: item.modified,
            logical: item.logical
        )
    }

    private var isMedia: Bool {
        guard !item.isDirectory, !item.isPackage, !item.isCloudOnly, !item.needsLocalFile else {
            return false
        }
        let kind = FileKindTable.kind(forName: item.name)
        return kind == .image || kind == .video
    }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.medium)
                    .scaledToFill()
            } else {
                Image(systemName: item.isPackage
                    ? "shippingbox.fill"
                    : (item.isDirectory ? "folder.fill" : "doc.fill"))
                    .foregroundStyle(Palette.accent)
            }
        }
        .frame(width: 28, height: 28)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .modifier(ThumbnailRequest(source: thumbnails, key: previewKey, image: $image))
    }
}
