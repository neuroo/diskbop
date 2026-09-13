//
//  DrawerView.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

/// The drawer of disks that are not plugged in.
///
/// Everyone with external drives has one, and the question it never answers is
/// *which* drive has the thing you want, and where that drive physically is.
/// DiskBop can answer the first from the index it kept, and the second only if
/// the owner writes it down — so there is a field for exactly that, in their
/// own words.
struct DrawerView: View {

    @Bindable var model: AppModel
    @State private var search = ""
    /// The drawer is about disks that are *not* here, so the search is too
    /// until somebody says otherwise.
    @State private var includesConnected = false
    @State private var hits: [Hit] = []
    @State private var isSearching = false

    struct Hit: Identifiable {
        let disk: Disk
        let node: Int32
        let name: String
        let path: String
        let size: Int64
        let modified: Date?
        var id: String { "\(disk.identity.rawValue)-\(node)" }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                searchField
                Toggle("Include connected disks", isOn: $includesConnected)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))
                    .onChange(of: includesConnected) { runSearch() }
                if !search.isEmpty {
                    results
                }
                if model.drawerDisks.isEmpty {
                    empty
                } else {
                    DiskGrid(model: model, disks: model.drawerDisks) { disk, isFocused, open in
                        DrawerCard(model: model, disk: disk, isFocused: isFocused, onOpen: open)
                    }
                }
            }
            .padding(28)
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            Mascot(size: 64)
            VStack(alignment: .leading, spacing: 4) {
                Text("The Drawer")
                    .font(.display(34, .bold))
                    .foregroundStyle(Palette.ink)
                Text("Every disk DiskBop has seen that isn't connected right now.")
                    .font(.system(size: 15))
                    .foregroundStyle(Palette.inkSoft)
            }
            Spacer()
            Button("Save a sheet of labels…") { saveSheet() }
                .buttonStyle(.bopQuiet)
                .disabled(model.drawerDisks.isEmpty)
                .help("Ten labels to a page, one for each disk in the drawer.")
        }
    }

    /// One page for the whole drawer. The folder lines come from each disk's
    /// own saved index, and an encrypted disk contributes none (rule 6).
    private func saveSheet() {
        let sheets = model.drawerDisks.map { disk in
            (disk: disk, folders: DrawerCard.largestFolders(of: disk) ?? [])
        }
        DiskLabel.saveSheet(for: sheets)
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(Palette.inkFaint)
            TextField("Search every disk DiskBop knows", text: $search)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .onSubmit { runSearch() }
                .onChange(of: search) { runSearch() }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background {
            Capsule().fill(Palette.surface).overlay {
                Capsule().strokeBorder(Palette.cardEdge, lineWidth: 1)
            }
        }
        .frame(maxWidth: 420, alignment: .leading)
    }

    @ViewBuilder
    private var results: some View {
        VStack(alignment: .leading, spacing: 0) {
            if hits.isEmpty {
                Text(isSearching ? "Looking…" : "Nothing with that name, on any disk DiskBop knows.")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.inkFaint)
                    .padding(14)
            } else {
                ForEach(hits) { hit in
                    HStack(spacing: 12) {
                        Image(systemName: "doc")
                            .foregroundStyle(Palette.accent)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(hit.name)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Palette.ink)
                            Text("\(hit.disk.volume.name) · \(hit.path)")
                                .font(.system(size: 11))
                                .foregroundStyle(Palette.inkFaint)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength: 8)
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(ByteText.short(hit.size))
                                .font(.system(size: 12))
                                .monospacedDigit()
                                .foregroundStyle(Palette.inkSoft)
                            Text(hit.modified.map {
                                $0.formatted(date: .abbreviated, time: .omitted)
                            } ?? "Unknown date")
                                .font(.system(size: 11))
                                .monospacedDigit()
                                .foregroundStyle(Palette.inkFaint)
                        }
                        // Only offered when it is actually possible.
                        if hit.disk.volume.isMounted {
                            Button("Reveal") { TrashService.reveal(hit.path) }
                                .buttonStyle(.bopQuiet)
                        } else {
                            Button("Look through") {
                                model.select(.disk(hit.disk.identity))
                            }
                            .buttonStyle(.bopQuiet)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    if hit.id != hits.last?.id {
                        Divider().overlay(Palette.cardEdge).padding(.leading, 46)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { CardBackground(radius: 12) }
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Mascot(size: 88)
            Text("The drawer is empty")
                .font(.display(17, .semibold))
                .foregroundStyle(Palette.ink)
            Text("Disks you have checked and then unplugged turn up here, "
                + "with what was on them.")
                .font(.system(size: 13))
                .foregroundStyle(Palette.inkSoft)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
        .background { CardBackground() }
    }

    /// Searches every saved index, connected or not.
    private func runSearch() {
        let needle = search.trimmingCharacters(in: .whitespaces)
        guard needle.count >= 2 else {
            hits = []
            return
        }
        isSearching = true
        defer { isSearching = false }

        var found: [Hit] = []
        let searched = includesConnected ? model.disks : model.drawerDisks
        for disk in searched {
            guard let inventory = disk.inventory else { continue }
            var query = FileQuery()
            query.searchText = needle
            query.minimumVisibleBytes = model.settings.minimumVisibleBytes
            let results = InventoryQuery.run(query, on: inventory, limit: 40)
            for node in results.nodes.prefix(20) {
                found.append(Hit(
                    disk: disk,
                    node: node,
                    name: inventory.name(of: Int(node)),
                    path: inventory.path(of: Int(node)),
                    size: inventory.allocatedSize[Int(node)],
                    modified: inventory.modifiedDate(of: Int(node))
                ))
            }
        }
        hits = Array(found.sorted { $0.size > $1.size }.prefix(60))
    }
}

/// One disk in the drawer.
private struct DrawerCard: View {
    @Bindable var model: AppModel
    let disk: Disk
    /// Where the keyboard is.
    var isFocused = false
    var onOpen: () -> Void
    @State private var isForgetting = false
    @State private var isComparing = false
    @State private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 18) {
                DriveArtwork(shape: .init(disk.volume), isDimmed: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(disk.volume.name)
                        .font(.display(19, .bold))
                        .foregroundStyle(Palette.ink)
                    Text(disk.volume.subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.inkSoft)
                        .padding(.bottom, 6)
                    Text(lastSeen)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.inkSoft)
                        .fixedSize(horizontal: false, vertical: true)
                    if !disk.identity.isStable {
                        Text("Identified by name and creation date. A reformatted disk with the "
                            + "same name could be mistaken for it.")
                            .font(.system(size: 10))
                            .foregroundStyle(Palette.inkFaint)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.bottom, 14)
            .contentShape(Rectangle())
            .onTapGesture { onOpen() }

            noteField
            // Everything but the note opens the disk. The note is a field to
            // type in, and a click that lands there belongs to it.
            VStack(alignment: .leading, spacing: 0) { biggest }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { onOpen() }
            Divider().overlay(Palette.cardEdge).padding(.vertical, 12)
            actions
        }
        .padding(20)
        .background {
            CardBackground()
            CardHighlight(isHovering: isHovering, isFocused: isFocused)
        }
        .onHover { isHovering = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(spokenLabel)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onOpen() }
        .confirmationDialog(
            "Forget \(disk.volume.name)?",
            isPresented: $isForgetting,
            titleVisibility: .visible
        ) {
            Button("Forget", role: .destructive) { model.forget(disk) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its saved file list, history and note will be deleted from this Mac. "
                + "Nothing on the disk itself changes.")
        }
        .sheet(isPresented: $isComparing) {
            CompareSheet(model: model, disk: disk)
        }
    }

    /// What the card is, in the order somebody would want to hear it: which
    /// disk, what state it is in, and when it was last here with how much room
    /// it had then. A remembered figure is never read out as a current one.
    private var spokenLabel: String {
        "\(disk.volume.name), \(disk.state.label), \(lastSeen)"
    }

    private var lastSeen: String {
        let day = disk.lastSeen.formatted(date: .abbreviated, time: .omitted)
        guard let capacity = disk.capacity else { return "Last seen \(day)." }
        return "Last seen \(day) · \(ByteText.short(capacity.available)) free then."
    }

    /// The one thing no amount of scanning can work out.
    private var noteField: some View {
        HStack(spacing: 8) {
            Image(systemName: "mappin.and.ellipse")
                .font(.system(size: 12))
                .foregroundStyle(Palette.inkFaint)
            TextField("e.g. blue one, top drawer", text: Binding(
                get: { disk.note },
                set: {
                    disk.note = String($0.prefix(80))
                    model.saveRecords()
                }
            ))
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .accessibilityLabel("Where this disk is kept")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background {
            Capsule().fill(Palette.surface).overlay {
                Capsule().strokeBorder(Palette.cardEdge, lineWidth: 1)
            }
        }
        .padding(.bottom, 12)
    }

    @ViewBuilder
    private var biggest: some View {
        if disk.volume.isEncrypted {
            Text("No file list is kept for an encrypted disk.")
                .font(.system(size: 12))
                .foregroundStyle(Palette.inkFaint)
        } else if let folders = largestFolders, !folders.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("What's on it")
                    .font(.system(size: 11, weight: .semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(Palette.inkFaint)
                ForEach(folders, id: \.name) { folder in
                    HStack {
                        Text(folder.name)
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.ink)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text(ByteText.short(folder.size))
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(Palette.inkSoft)
                    }
                }
            }
        } else {
            Text("No file list was kept for this disk.")
                .font(.system(size: 12))
                .foregroundStyle(Palette.inkFaint)
        }
        ForEach(largestEvents) { event in
            HStack(spacing: 8) {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.inkFaint)
                Text("\(event.title) · \(ByteText.short(event.allocated))")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.inkSoft)
                Spacer(minLength: 0)
            }
        }
        if let received = disk.receivedNote {
            Text(received)
                .font(.system(size: 11))
                .foregroundStyle(Palette.live)
        }
    }

    /// The biggest trips on this disk, so one can be found by when it
    /// happened rather than by what folder somebody put it in.
    private var largestEvents: [MediaEvents.Event] {
        guard let inventory = disk.inventory, !disk.mediaTable.isEmpty else { return [] }
        let children = disk.childIndex ?? ChildIndex(inventory)
        let set = MediaSet.of(inventory, children: children, table: disk.mediaTable)
        return MediaEvents.of(set, in: inventory, table: disk.mediaTable)
            .filter { $0.grouping == .run }
            .sorted { $0.allocated > $1.allocated }
            .prefix(3)
            .reduce(into: []) { $0.append($1) }
    }

    private var largestFolders: [(name: String, size: Int64)]? {
        Self.largestFolders(of: disk)
    }

    /// The five biggest folders on a disk, for its label.
    static func largestFolders(of disk: Disk) -> [(name: String, size: Int64)]? {
        guard let inventory = disk.inventory, !inventory.isEmpty else { return nil }
        let index = disk.childIndex ?? ChildIndex(inventory)
        return index.children(of: 0)
            .filter { inventory.isDirectory(Int($0)) }
            .map { (inventory.name(of: Int($0)), inventory.allocatedSize[Int($0)]) }
            .sorted { $0.1 > $1.1 }
            .prefix(5)
            .map { (name: $0.0, size: $0.1) }
    }

    private var actions: some View {
        HStack(spacing: 10) {
            Button("Look through") { model.select(.disk(disk.identity)) }
                .buttonStyle(.bopSoft)
                .disabled(disk.inventory == nil)
            Button("Save label…") { saveLabel() }
                .buttonStyle(.bopQuiet)
            Spacer()
            Menu {
                Button("Compare with…") { isComparing = true }
                    .disabled(disk.inventory == nil)
                Button("Forget this disk…") { isForgetting = true }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }

    private func saveLabel() {
        DiskLabel.save(for: disk, folders: largestFolders ?? [])
    }
}
