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
    @State private var hits: [LibrarySearch.Hit] = []
    @State private var displayed: LibrarySearch?
    @State private var savingSheet = false

    private var request: LibrarySearch {
        LibrarySearch(search, includingConnected: includesConnected, model: model)
    }

    var body: some View {
        let input = request
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                searchField
                Toggle("Include connected disks", isOn: $includesConnected)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))
                if !input.query.searchText.isEmpty {
                    if input.query.searchText.count < 2 {
                        Text("Type at least two characters.").foregroundStyle(Palette.inkSoft)
                    } else if displayed == input {
                        results
                    } else {
                        Text("Looking…").foregroundStyle(Palette.inkSoft)
                    }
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
        .task(id: input) {
            hits = []
            displayed = nil
            let result = await input.run()
            guard !Task.isCancelled, input == request else { return }
            hits = result
            displayed = input
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Disk library")
                    .font(.display(21, .semibold))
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
        guard !savingSheet else { return }
        savingSheet = true
        Task {
            defer { savingSheet = false }
            var sheets: [(disk: Disk, folders: [(name: String, size: Int64)])] = []
            for disk in model.drawerDisks {
                var folders: [(name: String, size: Int64)] = []
                if let inventory = disk.inventory, !disk.volume.isEncrypted {
                    let hidden = model.settings.showsHiddenFiles
                    let children = disk.childIndex
                    folders = await Task.detached(priority: .userInitiated) {
                        LibrarySummary.largest(inventory, children: children, includeHidden: hidden)
                    }.value
                    guard disk.inventory?.revision == inventory.revision else { continue }
                }
                sheets.append((disk, folders))
            }
            DiskLabel.saveSheet(for: sheets.filter { entry in
                model.drawerDisks.contains { $0 === entry.disk }
            })
        }
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(Palette.inkFaint)
            TextField("Search every disk DiskBop knows", text: $search)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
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
                Text("No matching files in the selected indexes.")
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
                            Text("\(hit.diskName) · \(hit.path)")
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
                        if hit.canReveal {
                            Button("Reveal") {
                                guard request == displayed else { return }
                                TrashService.reveal(hit.path)
                            }
                                .buttonStyle(.bopQuiet)
                        } else {
                            Button("Look through") {
                                guard request == displayed else { return }
                                model.select(.disk(hit.identity))
                                model.tab = .files
                                model.query.searchText = hit.name
                                model.runQuery()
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
            Image(systemName: "archivebox").font(.largeTitle).foregroundStyle(Palette.inkSoft)
            Text("No saved disks")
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
    @State private var summary: LibrarySummary?

    private var key: LibrarySummary.Key {
        LibrarySummary.Key(
            index: disk.inventory?.revision,
            media: disk.mediaUpdatedAt,
            hidden: model.settings.showsHiddenFiles
        )
    }

    private var current: LibrarySummary? {
        summary?.key == key && !disk.volume.isEncrypted ? summary : nil
    }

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
        .task(id: key) {
            summary = nil
            guard let inventory = disk.inventory, !disk.volume.isEncrypted else { return }
            let value = await LibrarySummary.read(
                inventory, children: disk.childIndex, table: disk.mediaTable, key: key
            )
            if !Task.isCancelled, key == value.key { summary = value }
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
        } else if let folders = current?.folders, !folders.isEmpty {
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
        } else if disk.inventory == nil {
            Text("No file list was kept for this disk.")
                .font(.system(size: 12))
                .foregroundStyle(Palette.inkFaint)
        }
        ForEach(current?.events ?? []) { event in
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
        DiskLabel.save(for: disk, folders: current?.folders ?? [])
    }
}
