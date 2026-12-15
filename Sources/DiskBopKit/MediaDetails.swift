//
//  MediaDetails.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

/// Everything known about one photo or video, in one column.
///
/// Every line here is either from the index, from what Spotlight recorded, or
/// from the owner's own mark. Where something is not known it says so in those
/// words — "No record of being opened" is an answer, and "never opened" would
/// be a claim nobody can make.
struct MediaDetails: View {

    let model: AppModel
    let disk: Disk
    let inventory: Inventory
    let node: Int32
    let thumbnails: Thumbnails

    @State private var image: NSImage?
    /// "Shares its storage with…", worked out when the item changes. The
    /// answer is a pass over the whole index; asking for it in the body ran
    /// one per redraw of a panel that redraws constantly.
    @State private var sharedPhrase: String?

    private var at: Int { Int(node) }
    private var flags: Inventory.Flags { inventory.flags(of: at) }
    private var entry: MediaTable.Entry? { disk.mediaTable[inventory.fileID[at]] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                preview
                Text(inventory.name(of: at))
                    .font(.display(15, .semibold))
                    .foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text(inventory.path(of: at))
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.inkFaint)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 6) {
                    row("Size", ByteText.short(inventory.allocatedSize[at]))
                    if inventory.logicalSize[at] != inventory.allocatedSize[at] {
                        row("Data", ByteText.short(inventory.logicalSize[at]))
                    }
                    if let entry, entry.width > 0 {
                        row("Picture", "\(entry.width) × \(entry.height)")
                    }
                    if let entry, entry.duration > 0 {
                        row("Length", MediaCell.clock(entry.duration))
                    }
                    if let camera = entry.flatMap({ disk.mediaTable.string($0.camera) }) {
                        row("Camera", camera)
                    }
                    if let codec = entry.flatMap({ disk.mediaTable.string($0.codec) }) {
                        row("Codec", codec)
                    }
                    row("Taken", entry?.takenDate.map {
                        $0.formatted(date: .long, time: .shortened)
                    } ?? "No date taken recorded")
                    row("Changed", inventory.modifiedDate(of: at).map {
                        $0.formatted(date: .long, time: .omitted)
                    } ?? "Unknown date")
                    row("Last opened", entry?.lastOpenedDate.map {
                        $0.formatted(date: .long, time: .omitted)
                    } ?? "No record of being opened")
                    if let looked = entry?.lookedAt, entry?.wasLookedAt == true {
                        row("Looked at", Date(timeIntervalSinceReferenceDate: TimeInterval(looked))
                            .formatted(date: .abbreviated, time: .omitted))
                    }
                }

                if flags.contains(.dataless) {
                    note("Only in iCloud. It takes no room on this disk, and DiskBop will not "
                        + "download it. Download it in Finder first.")
                }
                if let sharedPhrase {
                    note(sharedPhrase)
                }
                if let twin = model.twinPhrase(for: node) {
                    note(twin + " DiskBop compares names, sizes and dates, never contents.")
                }

                HStack(spacing: 8) {
                    let actions = ItemActions(model, disk, inventory, node)
                    Button("Show in Finder", action: actions.reveal)
                        .buttonStyle(.bopQuiet)
                    Button("Open") {
                        NSWorkspace.shared.open(URL(filePath: inventory.path(of: at)))
                    }
                    .buttonStyle(.bopQuiet)
                    if actions.canMove {
                        Button(action: actions.move) { Image(systemName: "trash") }
                            .buttonStyle(.bopQuiet)
                            .accessibilityLabel(actions.trashTitle).help(actions.trashTitle)
                    }
                }
                Toggle("Chosen for review", isOn: Binding(
                    get: { model.review.contains(node: node, in: inventory) },
                    set: { _ in model.review.toggle(node: node, in: inventory) }
                ))
                .toggleStyle(.checkbox)
                .font(.system(size: 12))
            }
            .padding(16)
        }
        .frame(width: 280)
        .contextMenu { ItemCommands(actions: ItemActions(model, disk, inventory, node)) }
        .background(Palette.card)
        .task(id: node) {
            ask()
            sharedPhrase = inventory.sharedStoragePhrase(for: at)
        }
    }

    @ViewBuilder
    private var preview: some View {
        if let image {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Palette.surface)
                .frame(height: 150)
                .overlay {
                    Image(systemName: flags.contains(.dataless)
                        ? "icloud"
                        : inventory.fileKind(of: at).symbolName)
                        .font(.system(size: 24))
                        .foregroundStyle(Palette.inkFaint)
                }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Palette.inkFaint)
                .frame(width: 82, alignment: .leading)
            Text(value)
                .font(.system(size: 11))
                .foregroundStyle(Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(Palette.inkSoft)
            .fixedSize(horizontal: false, vertical: true)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Palette.surface)
            }
    }

    private func ask() {
        image = nil
        guard !flags.contains(.dataless) else { return }
        let path = inventory.path(of: at)
        thumbnails.request(path: path, size: 240, isCloudOnly: false) {
            image = thumbnails.image(for: Thumbnails.Key(path: path, size: 240))
        }
    }
}
