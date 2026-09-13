//
//  MediaCell.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

/// One photo or video in the grid.
///
/// The preview is asked for when the cell appears and cancelled when it goes
/// away; an item that lives only in iCloud never has one asked for at all, and
/// says why. Everything else on the cell comes from the index and the media
/// table, so a cell is complete and truthful before any picture arrives.
struct MediaCell: View {

    let model: AppModel
    let disk: Disk
    let inventory: Inventory
    let node: Int32
    let size: Double
    var stack: MediaGrouping.Stack?
    let thumbnails: Thumbnails
    let isChosen: Bool
    /// The details panel follows the cell under the pointer; it only appears
    /// when somebody asks for it.
    var isExpanded = false
    var onOpenStack: () -> Void = {}
    var onFocus: () -> Void = {}
    var onInfo: () -> Void = {}

    @State private var image: NSImage?
    @State private var isHovering = false

    private var at: Int { Int(node) }
    private var flags: Inventory.Flags { inventory.flags(of: at) }
    private var isCloudOnly: Bool { flags.contains(.dataless) }
    private var entry: MediaTable.Entry? { disk.mediaTable[inventory.fileID[at]] }
    private var isVideo: Bool { inventory.fileKind(of: at) == .video }

    var body: some View {
        VStack(spacing: 0) {
            picture
        }
        .frame(width: size, height: size)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.surface)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isChosen ? Palette.accent : Palette.cardEdge,
                    lineWidth: isChosen ? 2 : 1
                )
        }
        .overlay(alignment: .topLeading) { chooser }
        .overlay(alignment: .bottomLeading) { duration }
        .overlay(alignment: .bottomTrailing) { sizeBadge }
        .overlay(alignment: .topTrailing) { badges }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture(count: 2) { model.sift([node], on: disk, stacks: stack.map { [$0] } ?? []) }
        .onTapGesture { model.review.toggle(node: node, in: inventory) }
        .onHover { inside in
            isHovering = inside
            if inside { onFocus() }
        }
        .task(id: node) { ask() }
        .onDisappear {
            thumbnails.cancel(path: inventory.path(of: at), size: size)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .contextMenu { menu }
    }

    @ViewBuilder
    private var menu: some View {
        if model.canSift(disk) {
            Button("Open in Sift") { model.sift([node], on: disk, stacks: stack.map { [$0] } ?? []) }
        }
        Button(isChosen ? "Remove from review" : "Add to review") {
            model.review.toggle(node: node, in: inventory)
        }
        if !disk.isMap {
            Button("Show in Finder") { TrashService.reveal(inventory.path(of: at)) }
            Divider()
            Button("Move to Trash") { model.requestTrash([node]) }
        }
        Button("Info") { onInfo() }
    }

    @ViewBuilder
    private var picture: some View {
        if let image {
            Image(nsImage: image)
                .resizable()
                .interpolation(.medium)
                .scaledToFill()
                .frame(width: size, height: size)
                .clipped()
        } else {
            VStack(spacing: 6) {
                Image(systemName: isCloudOnly ? "icloud" : inventory.fileKind(of: at).symbolName)
                    .font(.system(size: 22))
                    .foregroundStyle(Palette.inkFaint)
                if isCloudOnly {
                    Text("Only in iCloud")
                        .font(.system(size: 10))
                        .foregroundStyle(Palette.inkFaint)
                }
            }
            .frame(width: size, height: size)
        }
    }

    private var chooser: some View {
        Toggle("", isOn: Binding(
            get: { isChosen },
            set: { _ in model.review.toggle(node: node, in: inventory) }
        ))
        .toggleStyle(.checkbox)
        .labelsHidden()
        .padding(6)
        .opacity(isHovering || isChosen ? 1 : 0)
    }

    @ViewBuilder
    private var duration: some View {
        if isVideo, let seconds = entry?.duration, seconds > 0 {
            badge(Self.clock(seconds))
        }
    }

    private var sizeBadge: some View {
        badge(ByteText.short(inventory.allocatedSize[at]))
    }

    @ViewBuilder
    private var badges: some View {
        HStack(spacing: 4) {
            if entry?.wasLookedAt == true {
                Image(systemName: "eye.fill").font(.system(size: 9))
            }
            if model.twinPhrase(for: node) != nil {
                Image(systemName: "square.on.square").font(.system(size: 9))
            }
            if let stack, stack.count > 1 {
                Button {
                    onOpenStack()
                } label: {
                    Text(isExpanded ? "×\(stack.count) ▾" : "×\(stack.count)")
                        .font(.system(size: 9, weight: .semibold))
                }
                .buttonStyle(.plain)
                .help(stack.kind == .burst
                    ? "A burst: shots within three seconds on the same camera."
                    : "Files with the same name, in the same place.")
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .background { Capsule().fill(.black.opacity(0.45)) }
        .padding(5)
        .opacity(hasBadges ? 1 : 0)
    }

    private var hasBadges: Bool {
        entry?.wasLookedAt == true || model.twinPhrase(for: node) != nil || (stack?.count ?? 0) > 1
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background { Capsule().fill(.black.opacity(0.45)) }
            .padding(5)
    }

    /// "IMG_1234, photo, 12 megabytes, taken 3 August 2019, last opened
    /// February 2022, not chosen"
    private var spoken: String {
        var parts = [
            inventory.name(of: at),
            isVideo ? "video" : "photo",
            ByteText.short(inventory.allocatedSize[at]),
        ]
        if let taken = entry?.takenDate {
            parts.append("taken \(taken.formatted(date: .abbreviated, time: .omitted))")
        }
        if let opened = entry?.lastOpenedDate {
            parts.append("last opened \(opened.formatted(date: .abbreviated, time: .omitted))")
        } else {
            parts.append("no record of being opened")
        }
        if isCloudOnly { parts.append("only in iCloud") }
        if let stack, stack.count > 1 {
            parts.append(stack.kind == .burst
                ? "burst of \(stack.count) photos"
                : "\(stack.count) files with the same name")
        }
        parts.append(isChosen ? "chosen" : "not chosen")
        return parts.joined(separator: ", ")
    }

    private func ask() {
        image = nil
        // A map is a list of somebody else's files and a disconnected disk is
        // not here: there is nothing to make a preview of, and asking would
        // be a hundred failures a screen.
        guard !disk.isMap, disk.volume.isMounted else { return }
        let path = inventory.path(of: at)
        if let held = thumbnails.image(for: Thumbnails.Key(path: path, size: Int(size))) {
            image = held
            return
        }
        thumbnails.request(path: path, size: size, isCloudOnly: isCloudOnly) {
            image = thumbnails.image(for: Thumbnails.Key(path: path, size: Int(size)))
        }
    }

    /// "1:04", "1:02:11".
    static func clock(_ seconds: Int32) -> String {
        let total = Int(seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let rest = total % 60
        if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, rest) }
        return String(format: "%d:%02d", minutes, rest)
    }
}
