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

    @State private var diff: InventoryDiff?
    @State private var days: [Date] = []
    @State private var isLoading = false
    @State private var search = ""
    @State private var isPickingDay = false
    @State private var isGapExpanded = false
    /// The folder each row is about, by file id. Built with the diff, because
    /// finding it inside the row meant walking the location's children three
    /// times per row on every redraw.
    @State private var nodesByFileID: [UInt64: Int32] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            RightNowStrip(model: model, disk: disk)
            header
            TimelineStrip(model: model, disk: disk, days: days)
            Divider().overlay(Palette.cardEdge)
            content
        }
        .task(id: reloadKey) { await reload() }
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
    private var reloadKey: String {
        "\(disk.identity.rawValue)-\(model.comparisonDay?.description ?? "")-\(query)"
    }

    private var query: String { "\(model.query.scope)-\(disk.filesUpdatedAt?.description ?? "")" }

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
        model.pins(for: disk)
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
        // Folders from the snapshot, files from the week of testimony: both
        // are "what DiskBop noticed", and neither is a claim about the rest.
        let touched = diff.changes.count + disk.changeLog.recent(
            within: max(0, Date().timeIntervalSince(diff.from))
        ).count
        // "−0 bytes" is arithmetic, not English.
        let movement: String
        switch (diff.bytesAdded, diff.bytesRemoved) {
        case (0, 0): movement = "nothing added or removed"
        case (_, 0): movement = "+\(added) and nothing removed"
        case (0, _): movement = "−\(removed) and nothing added"
        default: movement = "+\(added), −\(removed)"
        }
        var line = "Since then: \(movement), "
            + "\(Count.items(touched)) changed, that DiskBop noticed."
        if diff.isPartial {
            line += " Some folders could not be read, so these are floors."
        }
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
        } else if let diff, !visible(diff).isEmpty || !disappeared.isEmpty {
            ScrollView {
                LazyVStack(spacing: 0) {
                    GapSection(
                        gap: disk.gap,
                        isExpanded: $isGapExpanded,
                        heading: heading
                    )
                    folderSection(visible(diff))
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
        return nodesByFileID[change.key.fileID]
    }

    /// Only what is inside the folder being browsed, so Changes follows the
    /// same location Files does.
    private func visible(_ diff: InventoryDiff) -> [InventoryDiff.FolderChange] {
        let scope = Int(model.query.scope)
        guard scope < inventory.count else { return [] }
        return diff.inside(inventory.fileID[scope])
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
                Divider().overlay(Palette.cardEdge.opacity(0.6)).padding(.leading, 46)
            }
        }
    }

    /// What went away, from the week of testimony rather than from the
    /// snapshot: a file that arrived and left between two snapshots is
    /// invisible to a diff and is exactly what someone is looking for.
    private var disappeared: [FileChange] {
        let scope = Int(model.query.scope)
        let path = scope > 0 && scope < inventory.count ? inventory.path(of: scope) : nil
        let gone = disk.changeLog.disappeared(under: path)
        guard !search.isEmpty else { return Array(gone.prefix(200)) }
        return Array(gone.filter { $0.name.localizedCaseInsensitiveContains(search) }.prefix(200))
    }

    private func heading(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .textCase(.uppercase)
            .foregroundStyle(Palette.inkFaint)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.top, 14)
            .padding(.bottom, 6)
    }

    private func message(_ title: String, detail: String) -> some View {
        VStack(spacing: 10) {
            Mascot(size: 72)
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

    private func reload() async {
        isLoading = true
        defer { isLoading = false }
        days = model.historyDays(for: disk)
        let chosen = model.comparisonDay ?? days.first
        guard let chosen, let before = model.snapshot(chosen, for: disk) else {
            diff = nil
            return
        }
        diff = InventoryDiff(from: before, to: inventory)

        let children = disk.childIndex ?? ChildIndex(inventory)
        var byFileID: [UInt64: Int32] = [:]
        for child in children.children(of: model.query.scope) {
            byFileID[inventory.fileID[Int(child)]] = child
        }
        nodesByFileID = byFileID
    }
}
