//
//  OffloadSheet.swift
//  DiskBop
//

import AppKit
import SwiftUI
import DiskBopCore

/// Moving what has been chosen to another disk.
///
/// The button says the whole thing, because the whole thing is what happens:
/// copy, check, then the originals to the Trash. Nothing is written until
/// every check in front of it has passed, and the sentence underneath says
/// where the originals end up and that the space is not free yet.
struct OffloadSheet: View {

    let model: AppModel
    let disk: Disk

    @Environment(\.dismiss) private var dismiss
    @State private var destination: Disk?
    @State private var folder: URL?
    @State private var grant: FolderAccess.Grant?
    @State private var problem: String?
    /// Which chosen items share their bytes with something not chosen.
    ///
    /// Worked out once when the list changes. It was a computed property read
    /// from the body, and it walks the whole index *per chosen item* — so a
    /// sheet with forty items in it did forty passes over a million entries,
    /// on every redraw.
    @State private var sharedWarning: String?

    private var items: [ReviewSelection.Item] { model.review.chosen }
    private var total: Int64 { items.reduce(0) { $0 + $1.allocated } }

    private var candidates: [Disk] {
        model.disks.filter {
            $0.identity != disk.identity && $0.volume.isMounted && !$0.volume.isReadOnly && !$0.isMap
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let run = model.offloadRun {
                OffloadProgressView(run: run) { model.stopOffload() }
            } else if let outcome = model.offloadOutcome {
                OffloadOutcomeView(outcome: outcome) {
                    model.offloadOutcome = nil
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
        .frame(width: 640, height: 560)
        .background { WindowBackground() }
        .onAppear { if destination == nil { destination = candidates.first } }
        .task(id: items.count) { sharedWarning = sharedStorageWarning() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Move \(items.count) item\(items.count == 1 ? "" : "s") to another disk")
                .font(.display(20, .bold))
                .foregroundStyle(Palette.ink)

            HStack(spacing: 10) {
                Picker("To", selection: Binding(
                    get: { destination?.identity },
                    set: { identity in
                        destination = candidates.first { $0.identity == identity }
                        folder = nil
                    }
                )) {
                    ForEach(candidates) { candidate in
                        Text(label(for: candidate)).tag(candidate.identity as VolumeIdentity?)
                    }
                }
                .labelsHidden()
                Button("Choose a folder…") { chooseFolder() }
                    .buttonStyle(.bopQuiet)
            }

            if let first = items.first {
                Text("The first one goes to \(where_(first))")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkFaint)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            // Duplicating a video before editing makes two names for one set
            // of bytes. Moving one and leaving the other frees nothing on this
            // Mac, which is worth knowing before the copy rather than after.
            if let shared = sharedWarning {
                Text(shared)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let problem {
                Text(problem)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(20)
    }

    private func label(for candidate: Disk) -> String {
        guard let capacity = candidate.capacity else { return candidate.volume.name }
        return "\(candidate.volume.name) · \(ByteText.short(capacity.available)) free"
    }

    /// The exact destination of the first item, so there is no surprise.
    private func where_(_ item: ReviewSelection.Item) -> String {
        guard let root = target else { return "a folder you choose" }
        let relative = relativePath(of: item)
        return root.appending(path: relative).path(percentEncoded: false)
    }

    /// Chosen items whose bytes are shared with something that is not chosen.
    ///
    /// One map for the whole list rather than a walk of the index per item.
    private func sharedStorageWarning() -> String? {
        guard let inventory = disk.inventory else { return nil }
        let groups = StorageGroups(inventory)
        guard !groups.isEmpty else { return nil }
        let chosen = Set(items.map(\.path))
        var names: [String] = []
        for item in items {
            guard let node = disk.childIndex?.node(for: item.path, in: inventory) else { continue }
            let others = groups.sharing(with: Int(node), in: inventory)
            guard others.contains(where: { !chosen.contains(inventory.path(of: Int($0))) }) else {
                continue
            }
            names.append(item.name)
        }
        guard let first = names.first else { return nil }
        let subject = names.count == 1
            ? "“\(first)” shares its storage"
            : "\(names.count) of these share their storage"
        return "\(subject) with a file you have not chosen. Moving them frees nothing on "
            + "\(disk.volume.name) until the others go too."
    }

    private var target: URL? {
        folder
            ?? destination.flatMap { model.offloadFolder(on: $0) }
            ?? destination?.accessURL
            ?? destination?.volume.url
    }

    /// The path under the checked folder is preserved under the destination,
    /// so a trip that was in Movies/2019 still is.
    private func relativePath(of item: ReviewSelection.Item) -> String {
        let base = disk.accessURL?.path(percentEncoded: false) ?? disk.inventory?.rootPath ?? ""
        guard item.path.hasPrefix(base + "/") else {
            return (item.path as NSString).lastPathComponent
        }
        return String(item.path.dropFirst(base.count + 1))
    }

    private var list: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(items) { item in
                    HStack(spacing: 10) {
                        Image(systemName: item.isPackage
                            ? "shippingbox.fill"
                            : (item.isDirectory
                                ? "folder.fill"
                                : FileKindTable.kind(forName: item.name).symbolName))
                            .foregroundStyle(Palette.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Palette.ink)
                            Text(relativePath(of: item))
                                .font(.system(size: 10))
                                .foregroundStyle(Palette.inkFaint)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength: 8)
                        Text(ByteText.short(item.allocated))
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(Palette.inkSoft)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
                    Divider().overlay(Palette.cardEdge.opacity(0.6)).padding(.leading, 44)
                }
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("The originals go to the Trash on \(disk.volume.name) and still take up space "
                + "there until it is emptied.")
                .font(.system(size: 11))
                .foregroundStyle(Palette.inkFaint)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("\(items.count) item\(items.count == 1 ? "" : "s"), \(ByteText.short(total))")
                    .font(.display(13, .semibold))
                    .foregroundStyle(Palette.ink)
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.bopQuiet)
                    .keyboardShortcut(.cancelAction)
                Button(verb) { start() }
                    .buttonStyle(.bopFilled)
                    .disabled(target == nil || items.isEmpty)
            }
        }
        .padding(20)
    }

    /// The button says the whole thing.
    private var verb: String {
        let name = destination?.volume.name ?? "the disk"
        return "Copy \(items.count) to \(name), check them, then move the originals to the Trash"
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = "Choose where to put them."
        if let url = destination?.volume.url { panel.directoryURL = url }
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        folder = url
        grant = FolderAccess.Grant(url: url)
        // Kept, so the next offload to this disk does not ask again.
        if let destination { model.rememberOffloadFolder(url, on: destination) }
    }

    private func start() {
        guard let target, let destination else { return }
        problem = nil
        let prepared = items.map { item in
            Offload.Item(
                path: item.path,
                relativePath: relativePath(of: item),
                bytes: item.allocated,
                fileID: item.fileID,
                modified: item.modified,
                isDirectory: item.isDirectory
            )
        }
        // A file whose bytes are in iCloud cannot be copied without
        // downloading it, which is the owner's decision and their bandwidth.
        let inCloud = items.filter { item in
            guard let inventory = disk.inventory,
                  let node = disk.childIndex?.node(for: item.path, in: inventory) else {
                return false
            }
            return inventory.flags(of: Int(node)).contains(.dataless)
        }
        guard inCloud.isEmpty else {
            problem = inCloud.count == 1
                ? "“\(inCloud[0].name)” is only in iCloud. Download it in Finder first."
                : "\(inCloud.count) of these are only in iCloud. Download them in Finder first."
            return
        }

        do {
            try Offload.check(prepared, into: target)
        } catch Offload.Failure.notEnoughRoom(let needs, let has) {
            problem = "\(destination.volume.name) has \(ByteText.short(has)) free and these "
                + "need \(ByteText.short(needs))."
            return
        } catch Offload.Failure.destinationInsideSource {
            problem = "That folder is inside something you chose to move."
            return
        } catch {
            problem = "That folder can't be written to."
            return
        }
        Task {
            await model.runOffload(prepared, from: disk, to: destination, at: target, grant: grant)
        }
    }
}

/// While it runs. One line saying exactly where it is.
private struct OffloadProgressView: View {
    let run: OffloadRun
    var onStop: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Mascot(size: 72, face: .alert)
            Text(run.headline)
                .font(.display(17, .semibold))
                .foregroundStyle(Palette.ink)
            CapacityBar(fraction: run.fraction)
                .frame(width: 340)
            Text(run.detail)
                .font(.system(size: 12))
                .foregroundStyle(Palette.inkSoft)
            Button("Stop") { onStop() }
                .buttonStyle(.bopQuiet)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(28)
    }
}

/// What happened, itemised where it went wrong.
private struct OffloadOutcomeView: View {
    let outcome: OffloadOutcome
    var onDone: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Mascot(size: 76)
            Text(outcome.headline)
                .font(.display(19, .bold))
                .foregroundStyle(Palette.ink)
                .multilineTextAlignment(.center)
            Text(outcome.detail)
                .font(.system(size: 12))
                .foregroundStyle(Palette.inkSoft)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            if !outcome.failures.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(outcome.failures, id: \.name) { failure in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(failure.name)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Palette.ink)
                                Text(failure.reason)
                                    .font(.system(size: 11))
                                    .foregroundStyle(Palette.warning)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background { CardBackground(radius: 10) }
                        }
                    }
                    .padding(.horizontal, 24)
                }
                .frame(maxHeight: 180)
            }

            HStack(spacing: 10) {
                Button("Open Trash") { TrashService.openTrash() }
                    .buttonStyle(.bopSoft)
                if let where_ = outcome.destination {
                    Button("Show in Finder") { TrashService.reveal(where_) }
                        .buttonStyle(.bopSoft)
                }
                Button("Done") { onDone() }
                    .buttonStyle(.bopFilled)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(28)
    }
}
