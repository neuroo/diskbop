//
//  FileRow.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

/// One result.
///
/// The bar beside the size is proportional to the largest file shown, so sizes
/// can be compared at a glance without reading the numbers. Size is also
/// always written out, because a bar alone is not information anyone can act
/// on and not information at all for someone who cannot see the difference.
struct FileRow: View {

    let inventory: Inventory
    let node: Int32
    let largest: Int64
    let isChosen: Bool
    /// Where the keyboard is. Not the same as being chosen for review.
    var isFocused = false
    /// Where the item is. Worth showing while searching a whole scope, and
    /// noise while browsing one folder, where everything is in the same place.
    var showsLocation: Bool
    /// What else this file looks like, if anything. Empty unless the tables
    /// have been built.
    var twin: String?
    /// The room this folder was given, measured. Nil unless it has one.
    var allowance: Allowances.Reading?
    /// A map is somebody else's disk, as a file: there is nothing here to
    /// move, and offering to would be a lie.
    var allowsTrash = true
    var allowsReveal = true
    var onToggle: () -> Void
    var onOpen: () -> Void
    var onTrash: () -> Void
    var onGiveAllowance: (() -> Void)?
    /// Media rows can go straight to Sift; a folder can be opened in the
    /// Media tab.
    var onSift: (() -> Void)?
    /// An app row can be asked what else belongs to it.
    var onFindLeftovers: (() -> Void)?
    var onShowInMedia: (() -> Void)?

    @State private var isHovering = false

    private var index: Int { Int(node) }
    private var flags: Inventory.Flags { inventory.flags(of: index) }
    private var isFolder: Bool {
        flags.contains(.directory) && !flags.contains(.package) && !flags.contains(.removed)
    }
    /// An app bundle, which is the one kind of package that leaves things in
    /// Library when it goes.
    private var isApp: Bool {
        flags.contains(.package) && inventory.name(of: index).hasSuffix(".app")
    }

    private var isMedia: Bool {
        let kind = inventory.fileKind(of: index)
        return !isFolder && (kind == .image || kind == .video)
    }

    var body: some View {
        let name = inventory.name(of: index)
        let unknown = isFolder && inventory.descendants[index] == 0
            && (flags.contains(.unreadable) || inventory.stoppedEarly)
        let size = unknown ? "—" : ByteText.short(inventory.allocatedSize[index])
        let date = dateText
        let notes = ([detail] + badges).compactMap(\.self).joined(separator: "  ·  ")
        let status = allowance.map(Allowances.phrase)
        let summary = [name, notes, status, size, date, twin].compactMap { $0 }.joined(separator: ", ")
        return HStack(spacing: 0) {
            Image(systemName: isChosen ? "checkmark.square.fill" : "square")
                .font(.system(size: 15))
                .foregroundStyle(isChosen ? Palette.accent : Palette.inkFaint)
                .frame(width: 38, height: 44)
                .contentShape(Rectangle())
                .onTapGesture { onToggle() }
                .help("Add to review")
                .accessibilityLabel("Choose \(name) for review")
                .accessibilityValue(isChosen ? "Chosen" : "Not chosen")
                .accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction { onToggle() }
            labels(name: name, notes: notes, status: status, bytes: size, date: date)
                .contentShape(Rectangle())
                .onTapGesture { if isFolder { onOpen() } }
                .onTapGesture(count: 2) { if !isFolder { reveal() } }
                .help(name)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(summary)
                .accessibilityAction { if isFolder { onOpen() } else { reveal() } }
            if let twin {
                Image(systemName: "square.on.square")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkFaint)
                    .help(twin + " DiskBop compares names, sizes and dates, never contents.")
                    .accessibilityLabel(twin)
                    .frame(width: 18)
            } else {
                Color.clear.frame(width: 18, height: 1)
            }
            if allowsReveal { RevealButton(reveal: reveal) }
            if isFolder {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isHovering ? Palette.accent : Palette.inkFaint)
                    .frame(width: 22, height: 44)
                    .contentShape(Rectangle())
                    .onTapGesture { onOpen() }
                    .accessibilityHidden(true)
            } else {
                Color.clear.frame(width: 22, height: 1)
            }
        }
        .padding(.horizontal, 4)
        .frame(height: status == nil ? 51 : 67)
        .background {
            Canvas { context, size in
                let drawing = StorageRowDrawing(context, size)
                drawing.background(active: isChosen, hovered: isHovering, focused: isFocused)
                let line = CGRect(x: 58, y: size.height - 1, width: max(0, size.width - 58), height: 1)
                context.fill(Path(line), with: .color(Palette.cardEdge.opacity(0.68)))
            }
        }
        .onHover { isHovering = $0 }
        .contextMenu {
            if isFolder {
                if flags.contains(.unreadable) {
                    if allowsReveal { Button("Choose Folder…") { onOpen() } }
                } else {
                    Button("Open") { onOpen() }
                }
                if let onShowInMedia, !flags.contains(.unreadable) {
                    Button("Show in Media") { onShowInMedia() }
                }
            }
            if let onSift, isMedia {
                Button("Open in Sift") { onSift() }
            }
            if let onFindLeftovers, isApp {
                Button("What did this app leave behind?…") { onFindLeftovers() }
            }
            if allowsReveal { Button("Show in Finder") { reveal() } }
            Button(isChosen ? "Remove from review" : "Add to review") { onToggle() }
            if isFolder, let onGiveAllowance {
                Button(allowance == nil ? "Give this folder an allowance…" : "Change its allowance…") {
                    onGiveAllowance()
                }
            }
            if allowsTrash {
                Divider()
                // Named for what it does. "Delete" would be a lie: this moves
                // the item to the Trash, where it can be put back.
                Button("Move to Trash…", systemImage: "trash", role: .destructive) { onTrash() }
            }
        }
    }

    private func reveal() {
        if allowsReveal { TrashService.reveal(inventory.path(of: index)) }
    }

    private func labels(
        name: String, notes: String, status: String?, bytes: String, date: String
    ) -> some View {
        Canvas { context, size in
            var drawing = StorageRowDrawing(context, size)
            let center = size.height / 2
            let meter = size.width > 390 ? 90.0 : 0
            let labelWidth = size.width - 167 - meter
            let font = Font.system(size: 13, weight: .medium)
            let secondary = Font.system(size: 11)
            drawing.icon(symbol, at: 15, center: center, points: 15, color: Palette.accent)
            drawing.label(
                name,
                at: CGPoint(x: 38, y: notes.isEmpty ? center - 8 : 9),
                width: labelWidth,
                font: font,
                color: isFolder && isHovering ? Palette.accent : Palette.ink
            )
            if !notes.isEmpty {
                drawing.label(
                    notes,
                    at: CGPoint(x: 38, y: 26),
                    width: labelWidth,
                    font: secondary,
                    color: Palette.inkSoft
                )
            }
            if let status {
                drawing.label(
                    status,
                    at: CGPoint(x: 38, y: 42),
                    width: labelWidth,
                    font: secondary,
                    color: allowance?.isOver == true ? Palette.warning : Palette.inkFaint
                )
            }
            if meter > 0 {
                let track = CGRect(x: size.width - 113 - meter, y: center - 3, width: meter, height: 6)
                drawing.bar(track, share: fraction, tint: Palette.accent.opacity(0.85))
            }
            drawing.label(
                bytes,
                at: CGPoint(x: size.width - 108, y: center - 16),
                width: 100,
                font: font.monospacedDigit(),
                color: Palette.ink,
                alignRight: true
            )
            drawing.label(
                date,
                at: CGPoint(x: size.width - 108, y: center + 1),
                width: 100,
                font: secondary.monospacedDigit(),
                color: Palette.inkSoft,
                alignRight: true
            )
        }
        .lineLimit(1).truncationMode(.middle).font(.system(size: 13))
    }

    private var fraction: Double {
        largest > 0 ? Double(inventory.allocatedSize[index]) / Double(largest) : 0
    }

    private var symbol: String {
        if flags.contains(.package) { return "shippingbox.fill" }
        if flags.contains(.directory) { return "folder.fill" }
        return inventory.fileKind(of: index).symbolName
    }

    /// "Unknown" is its own answer and is never dressed up as a date.
    private var dateText: String {
        guard let date = inventory.modifiedDate(of: index) else { return "Unknown date" }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    private var badges: [String] {
        var badges: [String] = []
        // A cloud placeholder's size is real and its storage is not, so saying
        // so is the difference between honest and misleading.
        if flags.contains(.dataless) { badges.append("Only in iCloud") }
        if flags.contains(.duplicateLink) { badges.append("Same file, counted once") }
        if flags.contains(.package), inventory.descendants[index] > 0 { badges.append("Package") }
        if flags.contains(.incompleteSubtree) { badges.append("Partly unreadable") }
        return badges
    }

    /// A folder says how much is in it; a file says where it is, but only
    /// when that is not simply "here".
    private var detail: String? {
        if isFolder || flags.contains(.package) {
            let count = Int(inventory.descendants[index])
            if count > 0 { return Count.items(count) }
            if flags.contains(.unreadable) { return "Couldn’t read" }
            if inventory.stoppedEarly { return "Size unknown" }
            return flags.contains(.package) ? "Package" : "Empty"
        }
        guard showsLocation else { return nil }
        let parent = Int(inventory.parent[index])
        return parent > 0 ? inventory.path(of: parent) : inventory.root.lastPathComponent
    }
}
