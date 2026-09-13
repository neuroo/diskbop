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
    /// Which chosen items share their bytes with something that is not
    /// chosen, worked out once when the list changes.
    ///
    /// It was worked out inside the row, which meant a pass over the whole
    /// index per row per redraw — forty rows on a million-entry disk is eighty
    /// milliseconds of somebody's scrolling, spent answering the same question
    /// forty times.
    /// Everything worth knowing about each chosen item, worked out once when
    /// the list changes — for the same reason as `shared` above, and resolved
    /// by path rather than by the node number the row was picked with, since a
    /// refresh may have renumbered everything since.
    @State private var cautions: [String: [Caution]] = [:]

    /// Two names for one set of bytes: moving one of them frees nothing while
    /// the other is still there, and the review sheet is the last place that
    /// can be said before anything moves.
    ///
    /// One pass for the list. Almost every disk has no clones at all, and the
    /// first line here is what makes that case free.
    private func sharedStorage() -> [String: String] {
        guard let inventory = disk.inventory, !inventory.cloneIDs.isEmpty else { return [:] }
        let chosen = Set(model.review.chosen.map(\.path))
        var found: [String: String] = [:]
        for item in model.review.chosen {
            guard let node = disk.childIndex?.node(for: item.path, in: inventory) else { continue }
            let others = inventory.sharingStorage(with: Int(node))
            guard others.contains(where: { !chosen.contains(inventory.path(of: Int($0))) }) else {
                continue
            }
            found[item.path] = inventory.sharedStoragePhrase(for: Int(node))
        }
        return found
    }

    /// The plain-language facts about every chosen item, in one list.
    ///
    /// This is the last screen before anything moves, and the only one holding
    /// the whole selection — so it is where "this is an app", "this folder is
    /// twelve thousand things" and "an app put this here" have to be said.
    /// None of them is advice: the decision stays with the person, and the app
    /// never says anything is safe to remove.
    ///
    /// They arrive as one ordered list rather than three differently-coloured
    /// sentences per row. **What would be lost comes first** — a row where the
    /// reassuring line is on top and the warning is below it is a row that
    /// gets read as far as the reassurance.
    private func cautionsForEverything() -> [String: [Caution]] {
        guard let inventory = disk.inventory, let children = disk.childIndex else { return [:] }
        let sharing = sharedStorage()
        var found: [String: [Caution]] = [:]
        for item in model.review.chosen {
            guard let node = children.node(for: item.path, in: inventory) else { continue }
            var said = Cautions.about(Int(node), in: inventory)
            if let phrase = sharing[item.path] { said.append(Caution(phrase, .warning)) }
            // A copy somewhere else is a fact, not a permission: it goes in
            // the same list, in the same colour as everything else.
            if let twin = model.twinPhrase(for: Int32(node)) { said.append(Caution(twin)) }
            guard !said.isEmpty else { continue }
            // Partitioned rather than sorted: `sorted(by:)` wants a strict
            // weak ordering and would be free to reorder two warnings between
            // one redraw and the next, which on this screen means a sentence
            // moving under somebody's pointer as they read it.
            found[item.path] = said.filter { $0.weight == .warning }
                + said.filter { $0.weight == .note }
        }
        return found
    }

    private var mentionsACopyElsewhere: Bool {
        cautions.values.contains { $0.contains { $0.text.hasPrefix("Also ") } }
    }

    private var hidden: [ReviewSelection.Item] {
        guard let inventory = disk.inventory else { return [] }
        return model.review.hiddenFrom(model.results, in: inventory)
    }

    var body: some View {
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
        .task(id: model.review.count) { cautions = cautionsForEverything() }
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
            if !hidden.isEmpty {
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
            if mentionsACopyElsewhere {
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
                        ReviewThumbnail(item: item, thumbnails: thumbnails)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Palette.ink)
                            Text(item.path)
                                .font(.system(size: 11))
                                .foregroundStyle(Palette.inkFaint)
                                .lineLimit(2)
                                .truncationMode(.middle)
                            ForEach(cautions[item.path] ?? []) { caution in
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
                Text("Moving these does not free up the space by itself.")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkFaint)
            }
            Spacer()
            Button("Cancel") { dismiss() }
                .buttonStyle(.bopQuiet)
            Button(isWorking ? "Moving…" : "Move \(model.review.count) to Trash") {
                move()
            }
            .buttonStyle(.bopFilled)
            .disabled(isWorking || model.review.isEmpty)
        }
        .padding(20)
    }

    private func move() {
        isWorking = true
        Task {
            // The same single path everything else moves through, so the
            // review list and a row's own menu cannot behave differently.
            await model.moveToTrash(model.review.chosen)
            isWorking = false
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
            Mascot(size: 80)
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

    @State private var image: NSImage?

    private var isMedia: Bool {
        guard !item.isDirectory, !item.isPackage else { return false }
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
        .task {
            guard isMedia else { return }
            thumbnails.request(path: item.path, size: 28, isCloudOnly: false) {
                image = thumbnails.image(for: Thumbnails.Key(path: item.path, size: 28))
            }
        }
    }
}
