//
//  MediaView.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

/// The Reel: the photos and videos in this location, as pictures.
///
/// Grouped by event, because "the Lisbon trip" is how people remember media
/// and "August" is not. Beside every event is the sentence that lets somebody
/// act — whether it is already on another disk — and three buttons they can
/// press. Nothing is preselected and nothing is judged.
struct MediaView: View {

    let model: AppModel
    let disk: Disk
    let inventory: Inventory

    @State private var set = MediaSet(items: [])
    @State private var results: MediaResults?
    /// Every event in this location, grouped once. A lens narrows these
    /// rather than causing them to be worked out again.
    @State private var wholeEvents: [MediaEvents.Event] = []
    @State private var events: [MediaEvents.Event] = []
    /// "All 8 are also on Travel backup" per event, worked out with the events
    /// themselves. Each one asks about every item in its event, so doing it in
    /// the heading meant four hundred twin lookups a redraw.
    @State private var elsewhere: [String: String] = [:]
    @State private var roll = MediaRoll.empty
    @State private var cellSize: Double = 160
    @State private var isReadingDates = false

    private var query: MediaQuery { model.mediaQuery }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(Palette.cardEdge)
            content
        }
        .task(id: setKey) { await reload() }
        .task(id: queryKey) { apply() }
        .onDisappear { disk.mediaGatherer?.cancel() }
        .sheet(isPresented: $isReadingDates) {
            ReadDatesSheet(
                model: model, disk: disk, items: set.items, generation: set.generation
            )
        }
    }

    /// What makes the location itself different: a different disk, a
    /// different folder, a new index, new answers from Spotlight.
    private var setKey: String {
        "\(disk.identity.rawValue)-\(model.query.scope)-\(disk.filesUpdatedAt?.description ?? "")"
            + "-\(disk.mediaTable.count)"
    }

    /// What makes the *view* of it different. Changing a chip must not cost
    /// what opening the tab costs.
    private var queryKey: String {
        "\(query.lens.rawValue)-\(query.sort.rawValue)-\(query.months.count)"
            + "-\(query.searchText)-\(query.minimumBytes)"
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(summary)
                    .font(.display(15, .semibold))
                    .foregroundStyle(Palette.ink)
                Spacer(minLength: 12)
                Slider(value: $cellSize, in: 110...240)
                    .frame(width: 90)
                    .help("Cell size")
                    .accessibilityLabel("Cell size")
                sortMenu
                Button(model.isShowingSources ? "Hide sources" : "Sources") {
                    model.isShowingSources.toggle()
                }
                .buttonStyle(.bopQuiet)
                .disabled(set.withRecords == 0)
            }
            HStack(spacing: 10) {
                Text(coverage)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkFaint)
                    .fixedSize(horizontal: false, vertical: true)
                // Offered only where Spotlight has no record, because that is
                // the only case where opening files buys anything.
                if set.withRecords == 0, !set.items.isEmpty, !disk.isMap, disk.volume.isMounted {
                    Button("Read dates from the files…") { isReadingDates = true }
                        .buttonStyle(.bopQuiet)
                }
                Spacer(minLength: 0)
            }
            ForEach(libraries) { library in LibraryCard(library: library) }
            lenses
            if !roll.months.isEmpty {
                RollStrip(
                    roll: roll,
                    selected: query.months,
                    onPick: { key in
                        var updated = query
                        if updated.months.contains(key) {
                            updated.months.remove(key)
                        } else {
                            updated.months.insert(key)
                        }
                        model.mediaQuery = updated
                    },
                    onExtend: { key in
                        var updated = query
                        // From whatever is already picked to here, inclusive:
                        // a trip that ran over a month boundary is two bars.
                        let anchor = updated.months.min() ?? key
                        updated.months = Set(min(anchor, key)...max(anchor, key))
                        model.mediaQuery = updated
                    },
                    onClear: {
                        var updated = query
                        updated.months = []
                        model.mediaQuery = updated
                    }
                )
            }
            if model.isShowingSources { sources }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
    }

    /// "12,400 photos and 640 videos, 184 GiB, in Movies."
    private var summary: String {
        guard !set.items.isEmpty else { return "No photos or videos here" }
        var parts: [String] = []
        if set.photoCount > 0 {
            parts.append(set.photoCount == 1 ? "1 photo" : "\(set.photoCount.formatted()) photos")
        }
        if set.videoCount > 0 {
            parts.append(set.videoCount == 1 ? "1 video" : "\(set.videoCount.formatted()) videos")
        }
        let where_ = model.query.scope == 0
            ? disk.volume.name
            : inventory.name(of: Int(model.query.scope))
        let size = inventory.isCompletelyCovered
            ? ByteText.short(set.allocated)
            : ByteText.atLeast(set.allocated)
        return "\(parts.joined(separator: " and ")), \(size), in \(where_)."
    }

    /// What is known, and what is not, before anybody reads a figure.
    private var coverage: String {
        guard !set.items.isEmpty else { return "" }
        if disk.isMap {
            return "Disk map. These are the names, sizes and dates as they were when it was "
                + "saved; there are no pictures to show."
        }
        if !disk.volume.isMounted {
            return "Not connected. These are the names, sizes and dates from the last check; "
                + "there are no pictures to show."
        }
        if disk.isGatheringMedia {
            guard disk.mediaGathered > 0, disk.mediaToGather > 0 else { return "Asking Spotlight…" }
            return "Asking Spotlight… \(disk.mediaGathered.formatted()) of about "
                + "\(disk.mediaToGather.formatted())"
        }
        guard set.withRecords > 0 else {
            return "Spotlight hasn't indexed this disk, so dates taken and last opened aren't "
                + "available. Names, sizes and dates changed are."
        }
        let share = Int((Double(set.withRecords) / Double(set.items.count) * 100).rounded())
        return "Spotlight has records for \(share)% of them."
    }

    private var sortMenu: some View {
        Picker("Sort", selection: Binding(
            get: { query.sort },
            set: { sort in
                var updated = query
                updated.sort = sort
                model.mediaQuery = updated
            }
        )) {
            ForEach(MediaQuery.Sort.allCases, id: \.self) { sort in
                Text(sort.label).tag(sort)
            }
        }
        .labelsHidden()
        .fixedSize()
    }

    private var lenses: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                ForEach(MediaLens.allCases) { lens in
                    LensChip(
                        lens: lens,
                        isOn: query.lens == lens,
                        count: counts[lens]
                    ) {
                        var updated = query
                        updated.lens = lens
                        model.mediaQuery = updated
                    }
                }
            }
            .padding(.vertical, 1)
        }
    }

    /// How many each lens would show. Worked out once per set, not per chip.
    @State private var counts: [MediaLens: Int] = [:]

    private var sources: some View {
        let table = MediaSources.of(set, table: disk.mediaTable)
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(table.sources) { source in
                Button {
                    // A row is a lens, where there is one for it. The camera
                    // rows narrow by search instead, which is what a camera
                    // name in a filename is.
                    var updated = query
                    switch source.name {
                    case "Screenshots": updated.lens = .screenshots
                    case "Screen recordings": updated.lens = .screenRecordings
                    case "No record": updated.lens = .noOpenRecord
                    default: updated.lens = .all
                    }
                    model.mediaQuery = updated
                } label: {
                    HStack(spacing: 8) {
                        Text(source.name)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Palette.ink)
                        Text(ByteText.short(source.allocated))
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(Palette.inkSoft)
                        Text(Count.items(source.items))
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.inkFaint)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.surface)
        }
    }

/// A library is one thing to the person who owns it, whichever app owns
    /// it: Photos, iMovie and Final Cut all keep their originals inside one,
    /// and what is in there is that app's business.
    private var libraries: [LibraryCard.Found] {
        let children = disk.childIndex ?? ChildIndex(inventory)
        var found: [LibraryCard.Found] = []
        for child in children.children(of: model.query.scope) {
            let name = inventory.name(of: Int(child))
            guard let app = LibraryCard.App(fileName: name) else { continue }
            found.append(LibraryCard.Found(
                name: name,
                size: inventory.allocatedSize[Int(child)],
                app: app
            ))
        }
        return found
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if set.items.isEmpty {
            empty
        } else if let results {
            MediaGrid(
                model: model,
                disk: disk,
                inventory: inventory,
                results: results,
                events: events,
                elsewhere: elsewhere,
                cellSize: cellSize,
                lens: query.lens
            )
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Mascot(size: 72)
            Text("Nothing here is a photo or a video")
                .font(.display(16, .semibold))
                .foregroundStyle(Palette.ink)
            Text("The Media tab shows photos and videos in the folder you are looking at.")
                .font(.system(size: 13))
                .foregroundStyle(Palette.inkSoft)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }

    // MARK: - Loading

    /// The location changed: everything is worked out again.
    private func reload() async {
        set = model.mediaSet(for: disk)
        roll = MediaRoll.of(set)
        counts = set.counts(in: inventory, twins: model.twinIndex, disk: disk.identity)
        wholeEvents = MediaEvents.of(set, in: inventory, table: disk.mediaTable)
        apply()

        // Asking Spotlight happens after the first paint, so the grid is on
        // screen from the index while macOS is being asked.
        await model.gatherMedia(for: disk)
        // And the tables behind "412 of 412 are also on Blue Lacie", which is
        // the sentence this whole screen exists to be able to say. Built off
        // the main thread, once, and only because somebody opened this tab.
        await model.prepareTwins()
        elsewhere = Dictionary(
            wholeEvents.compactMap { event in
                model.elsewhereSentence(for: event, on: disk).map { (event.id, $0) }
            },
            uniquingKeysWith: { first, _ in first }
        )
    }

    /// Only the lens, the sort or the months changed: the items are filtered
    /// and the events they belong to are narrowed, which is a set lookup
    /// rather than another grouping pass.
    private func apply() {
        let run = set.run(
            query,
            in: inventory,
            twins: model.twinIndex,
            disk: disk.identity
        )
        results = run
        guard query.isNarrowed else {
            events = wholeEvents
            return
        }
        let kept = Set(run.items.map(\.node))
        events = wholeEvents.compactMap { $0.narrowed(to: kept) }
    }
}

/// One lens, with what it would show.
private struct LensChip: View {
    let lens: MediaLens
    let isOn: Bool
    let count: Int?
    var onPick: () -> Void

    var body: some View {
        Button(action: onPick) {
            HStack(spacing: 5) {
                Text(lens.label)
                    .font(.system(size: 11, weight: isOn ? .semibold : .regular))
                if let count, count > 0 {
                    Text(count.formatted())
                        .font(.system(size: 10))
                        .monospacedDigit()
                        .foregroundStyle(isOn ? Palette.accent : Palette.inkFaint)
                }
            }
            .foregroundStyle(isOn ? Palette.accent : Palette.inkSoft)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background {
                Capsule()
                    .fill(isOn ? Palette.accentSoft : .clear)
                    .overlay { Capsule().strokeBorder(Palette.cardEdge, lineWidth: isOn ? 0 : 1) }
            }
        }
        .buttonStyle(.plain)
        .disabled((count ?? 0) == 0 && lens != .all)
    }
}
