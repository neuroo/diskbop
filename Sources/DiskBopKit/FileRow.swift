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
    var onToggle: () -> Void
    var onOpen: () -> Void
    var onTrash: () -> Void
    var onGiveAllowance: (() -> Void)?
    /// Media rows can go straight to Sift; a folder can be opened in the
    /// Media tab.
    var onSift: (() -> Void)?
    var onShowInMedia: (() -> Void)?

    @State private var isHovering = false

    private var index: Int { Int(node) }
    private var flags: Inventory.Flags { inventory.flags(of: index) }
    private var isFolder: Bool { InventoryQuery.isNavigable(node, in: inventory) }
    private var isMedia: Bool {
        let kind = inventory.fileKind(of: index)
        return !isFolder && (kind == .image || kind == .video)
    }

    var body: some View {
        HStack(spacing: 12) {
            Toggle("", isOn: Binding(get: { isChosen }, set: { _ in onToggle() }))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .help("Add to the review list. Nothing is moved until you say so.")

            Image(systemName: symbol)
                .font(.system(size: 15))
                .foregroundStyle(Palette.accent)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(inventory.name(of: index))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(isFolder && isHovering ? Palette.accent : Palette.ink)
                        .lineLimit(1)
                    ForEach(badges, id: \.self) { badge in
                        Text(badge)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Palette.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background { Capsule().fill(Palette.accentSoft) }
                    }
                }
                if let detail {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.inkFaint)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                if let allowance { allowancePill(allowance) }
            }

            Spacer(minLength: 12)

            CapacityBar(fraction: fraction, height: 6, tint: Palette.accent.opacity(0.85))
                .frame(width: 90)

            VStack(alignment: .trailing, spacing: 2) {
                Text(ByteText.short(inventory.allocatedSize[index]))
                    .font(.system(size: 13, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Palette.ink)
                Text(dateText)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(Palette.inkFaint)
            }
            .frame(width: 112, alignment: .trailing)

            if let twin {
                Image(systemName: "square.on.square")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkFaint)
                    .help(twin + " DiskBop compares names, sizes and dates, never contents.")
                    .accessibilityLabel(twin)
            }

            if allowsTrash {
                Button {
                    TrashService.reveal(inventory.path(of: index))
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                        .foregroundStyle(isHovering ? Palette.accent : Palette.inkFaint)
                }
                .buttonStyle(.plain)
                .help("Show in Finder")
            }

            // Only where there is something to go into, so the row's shape
            // says whether it is a way in or a leaf.
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isHovering ? Palette.accent : Palette.inkFaint)
                .opacity(isFolder ? 1 : 0)
                .frame(width: 10)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isChosen ? Palette.accentSoft : (isHovering ? Palette.surface : .clear))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Palette.accent, lineWidth: isFocused ? 1.5 : 0)
                }
        }
        .onHover { isHovering = $0 }
        .contentShape(Rectangle())
        // A folder opens on a single click, because that is what a folder in a
        // list does. A file needs a deliberate double click to be revealed, so
        // clicking about in the list never throws you into Finder.
        .onTapGesture { if isFolder { onOpen() } }
        .onTapGesture(count: 2) {
            if !isFolder, allowsTrash { TrashService.reveal(inventory.path(of: index)) }
        }
        .contextMenu {
            if isFolder {
                Button("Open") { onOpen() }
                if let onShowInMedia {
                    Button("Show in Media") { onShowInMedia() }
                }
            }
            if let onSift, isMedia {
                Button("Open in Sift") { onSift() }
            }
            if allowsTrash {
                Button("Show in Finder") { TrashService.reveal(inventory.path(of: index)) }
            }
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
                Button("Move to Trash") { onTrash() }
            }
        }
    }

    /// "12 GiB of 20 GiB allowance", or what it is over by. Faint until it is
    /// over, because being under an allowance is not news.
    private func allowancePill(_ reading: Allowances.Reading) -> some View {
        HStack(spacing: 4) {
            if reading.isOver {
                Image(systemName: "gauge.with.needle")
                    .font(.system(size: 9))
                    .accessibilityHidden(true)
            }
            Text(Allowances.phrase(reading))
                .font(.system(size: 10, weight: reading.isOver ? .medium : .regular))
        }
        .foregroundStyle(reading.isOver ? Palette.warning : Palette.inkFaint)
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
        if flags.contains(.package) { badges.append("Package") }
        if flags.contains(.incompleteSubtree) { badges.append("Partly unreadable") }
        return badges
    }

    /// A folder says how much is in it; a file says where it is, but only
    /// when that is not simply "here".
    private var detail: String? {
        if isFolder || flags.contains(.package) {
            let count = Int(inventory.descendants[index])
            if count > 0 { return Count.items(count) }
            return flags.contains(.package) ? "Package" : "Empty"
        }
        guard showsLocation else { return nil }
        let parent = Int(inventory.parent[index])
        return parent > 0 ? inventory.path(of: parent) : inventory.root.lastPathComponent
    }
}
