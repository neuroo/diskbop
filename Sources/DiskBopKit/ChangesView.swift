//
//  ChangesView.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

/// What grew, what shrank, and when.
///
/// The question behind almost every storage warning is "it was fine last week,
/// what happened?". Nothing else answers it, because nothing else was there.
/// Every figure on this screen carries *that DiskBop noticed*: it is testimony
/// about what the app saw, not a claim about everything that happened.
struct ChangesView: View {

    let model: AppModel
    let disk: Disk
    let inventory: Inventory

    @State private var page = HistoryReader.Page()
    @State private var completed: Key?
    @State private var disappeared: [FileChange] = []
    private var diff: InventoryDiff? { completed == reloadKey ? page.comparison : nil }
    private var days: [Date] { page.days }
    @State private var isLoading = false
    @State private var search = ""
    @State private var isPickingDay = false
    @State private var isGapExpanded = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            RightNowStrip(model: model, disk: disk)
            header
            TimelineStrip(model: model, disk: disk, days: days, pins: page.pins.count)
            Divider().overlay(Palette.cardEdge)
            content
        }
        .onChange(of: disk.scopeID) { isGapExpanded = false }
        .task(id: reloadKey) { await reload() }
        .task(id: searchKey) { await findMissing() }
        .sheet(isPresented: Binding(get: { model.isPinning },
                                    set: { model.isPinning = $0 })) {
            PinSheet(model: model, disk: disk)
        }
        .sheet(isPresented: $isPickingDay) {
            DayPicker(days: days) { day in
                model.comparisonDay = day
                isPickingDay = false
            }
        }
    }

    /// Everything that should make the comparison run again.
    private struct Key: Equatable {
        let disk: VolumeIdentity
        let day: Date?
        let revision: UInt64
        let scope: Int32
        let history: UInt64
    }

    private struct SearchKey: Equatable {
        let page: Key
        let search: String
        let revision: UInt64
    }

    private var reloadKey: Key {
        Key(
            disk: disk.identity,
            day: model.comparisonDay,
            revision: inventory.revision,
            scope: model.query.scope,
            history: disk.historyRevision
        )
    }

    private var searchKey: SearchKey {
        SearchKey(page: reloadKey, search: search, revision: disk.logRevision)
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("Comparing now with")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.inkSoft)
                comparisonMenu
                Spacer(minLength: 0)
            }
            if let state = stateNote {
                Text(state)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let diff {
                Text(summary(diff))
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.inkFaint)
                    .fixedSize(horizontal: false, vertical: true)
                if isBeyondTheRing(diff) {
                    // The change ring holds a week. Past that, folder totals
                    // are the whole answer and the tab says so rather than
                    // quietly showing fewer markers.
                    Text("Older than a week: folders only.")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.inkFaint)
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
    }

    private var comparisonMenu: some View {
        Menu {
            ForEach(offers, id: \.day) { offer in
                Button(offer.label) { model.comparisonDay = offer.day }
            }
            if offers.isEmpty {
                Text("No earlier day yet").foregroundStyle(Palette.inkFaint)
            }
            if !pinOffers.isEmpty {
                Divider()
                ForEach(pinOffers, id: \.day) { offer in
                    Button(offer.label) { model.comparisonDay = offer.day }
                }
            }
            if days.count > 1 {
                Divider()
                Button("Pick a day…") { isPickingDay = true }
            }
        } label: {
            Text(currentLabel)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.accent)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background {
            Capsule().fill(Palette.accentSoft)
        }
    }

    /// Named relative to today where a name exists, because "yesterday" is how
    /// people hold the question.
    private struct Offer {
        let day: Date
        let label: String
    }

    /// What is true about this disk's history that the rows cannot say for
    /// themselves.
    private var stateNote: String? {
        if disk.volume.isEncrypted {
            return "History for an encrypted disk is kept only while it is unlocked."
        }
        if disk.arePausedFileUpdates, let last = days.first {
            return "File updates are paused, so history stopped on "
                + last.formatted(.dateTime.day().month(.wide)) + "."
        }
        if !model.settings.keepsHistory {
            return "Keeping history is turned off in Settings, so nothing new is being recorded."
        }
        return nil
    }

    /// True when the comparison point is older than the change ring, which
    /// means file-level markers cannot be offered for it.
    private func isBeyondTheRing(_ diff: InventoryDiff) -> Bool {
        Date().timeIntervalSince(diff.from) > ChangeLog.retention
    }

    private var pinOffers: [Offer] {
        page.pins
            .filter { pin in days.contains { Calendar.current.isDate($0, inSameDayAs: pin.day) } }
            .map { Offer(day: $0.day, label: $0.name) }
    }

    private var offers: [Offer] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        return days.map { day in
            let gap = calendar.dateComponents([.day], from: day, to: today).day ?? 0
            let label: String
            switch gap {
            case ...0: label = "Earlier today"
            case 1: label = "Yesterday"
            case 2...13: label = "\(gap) days ago"
            case 14...59: label = "\(gap / 7) weeks ago"
            default: label = day.formatted(date: .abbreviated, time: .omitted)
            }
            return Offer(day: day, label: label)
        }
    }

    private var currentLabel: String {
        guard let day = model.comparisonDay ?? days.first else { return "nothing yet" }
        return offers.first { $0.day == day }?.label
            ?? day.formatted(date: .abbreviated, time: .omitted)
    }

    private func summary(_ diff: InventoryDiff) -> String {
        let added = ByteText.short(diff.bytesAdded)
        let removed = ByteText.short(diff.bytesRemoved)
        let movement: String
        switch (diff.bytesAdded, diff.bytesRemoved) {
        case (0, 0): movement = "No measurable change"
        case (_, 0): movement = "Up \(added)"
        case (0, _): movement = "Down \(removed)"
        default: movement = "Up \(added) in some folders, down \(removed) in others"
        }
        var line = movement + " across the scanned location."
        if diff.isPartial { line += " Some folders could not be compared." }
        return line
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if isLoading {
            message("Reading the history…", detail: "")
        } else if days.isEmpty {
            message(
                "DiskBop starts remembering from today",
                detail: "Come back tomorrow to see what changed. "
                    + "History is kept for the disks you are watching."
            )
        } else if page.differentLocation {
            message("Different folder", detail: "Choose a day when this folder was being scanned.")
        } else if diff != nil,
                  !page.rows.isEmpty || !disappeared.isEmpty || !search.isEmpty || disk.gap != nil {
            ScrollView {
                LazyVStack(spacing: 0) {
                    GapSection(
                        gap: disk.gap,
                        isExpanded: $isGapExpanded,
                        heading: heading
                    )
                    folderSection(page.rows)
                    DisappearedSection(
                        model: model,
                        disk: disk,
                        records: disappeared,
                        search: $search,
                        heading: heading
                    )
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
        } else if diff != nil {
            message(
                "Nothing changed here",
                detail: "No folder in this location grew or shrank since then, "
                    + "that DiskBop noticed."
            )
        } else {
            message("That day could not be read", detail: "Its history file may have been removed.")
        }
    }

    /// The folder a row is about, in today's index — a folder that has since
    /// disappeared has none, which is why this is optional and why those rows
    /// offer nothing to tick.
    private func node(of change: InventoryDiff.FolderChange) -> Int32? {
        guard change.kind != .disappeared else { return nil }
        guard completed == reloadKey, disk.inventory?.revision == inventory.revision,
              let node = page.nodes[change.key.fileID],
              inventory.name(of: Int(node)) == change.name else { return nil }
        return node
    }

    @ViewBuilder
    private func folderSection(_ changes: [InventoryDiff.FolderChange]) -> some View {
        if !changes.isEmpty {
            heading("Folders that changed")
            ForEach(changes) { change in
                ChangeRow(
                    change: change,
                    node: node(of: change),
                    isChosen: node(of: change).map {
                        model.review.contains(node: $0, in: inventory)
                    } ?? false,
                    since: model.comparisonDay ?? days.first,
                    onToggle: {
                        guard let node = node(of: change), !disk.isMap else { return }
                        model.review.toggle(node: node, in: inventory)
                    },
                    onOpen: {
                        guard let node = node(of: change) else { return }
                        model.open(folder: node)
                    }
                )
                .contextMenu {
                    if let node = node(of: change) {
                        ItemCommands(actions: ItemActions(model, disk, inventory, node))
                    }
                }
                Divider().overlay(Palette.cardEdge.opacity(0.6)).padding(.leading, 46)
            }
        }
    }
}

private extension ChangesView {
    func findMissing() async {
        await model.loadChangesIfNeeded(on: disk)
        guard !Task.isCancelled else { return }
        let key = searchKey
        let scope = Int(key.page.scope)
        let path = scope > 0 && scope < inventory.count ? inventory.path(of: scope) : inventory.rootPath
        let found = await HistoryReader.disappeared(in: disk.changeLog, under: path, search: search)
        guard !Task.isCancelled, key == searchKey else { return }
        disappeared = found
    }

    func heading(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .textCase(.uppercase)
            .foregroundStyle(Palette.inkFaint)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.top, 14)
            .padding(.bottom, 6)
    }

    func message(_ title: String, detail: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath").font(.largeTitle).foregroundStyle(Palette.inkSoft)
            Text(title)
                .font(.display(16, .semibold))
                .foregroundStyle(Palette.ink)
            if !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.inkSoft)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }

    // MARK: - Loading

    func reload() async {
        let key = reloadKey
        isLoading = true
        let updated = await HistoryReader(disk).compare(
            key.day, to: inventory, under: key.scope, children: disk.childIndex
        )
        guard !Task.isCancelled, key == reloadKey,
              disk.inventory?.revision == inventory.revision else { return }
        page = updated
        completed = key
        isLoading = false
    }
}
