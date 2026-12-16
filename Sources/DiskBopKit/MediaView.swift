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
    @State private var opened: MediaPage.Key?
    @State private var filtered: MediaQuery?
    @State private var libraries: [LibraryCard.Found] = []
    @State private var sourceRows: [MediaSources.Source] = []
    @State private var results: MediaResults?
    /// Every event in this location, grouped once. A lens narrows these
    /// rather than causing them to be worked out again.
    @State private var wholeEvents: [MediaEvents.Event] = []
    @State private var events: [MediaEvents.Event] = []
    /// Cross-disk matches per event, worked out with the events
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
        .task(id: query) { await filter() }
        .task(id: inventory.generation) {
            guard disk.inventory?.generation == inventory.generation else { return }
            await model.gatherMedia(for: disk)
        }
        .sheet(isPresented: $isReadingDates) {
            ReadDatesSheet(
                model: model, disk: disk, items: set.items, generation: set.generation
            )
        }
    }

    /// A new inventory renumbers nodes. A changed media file or a change to
    /// the viewer’s sources also matters. An unrelated log append does not.
    private var setKey: MediaPage.Key {
        MediaPage.Key(
            generation: inventory.generation,
            scope: model.query.scope,
            changed: disk.mediaUpdatedAt,
            revision: disk.mediaRevision,
            hidden: model.settings.showsHiddenFiles
        )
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
                if set.withRecords == 0, !set.items.isEmpty, !disk.isMap, disk.volume.isMounted,
                   opened == setKey, disk.includes(inventory) {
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
        guard opened == setKey else { return "Finding photos and videos…" }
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
        MediaFilters(selected: query.lens, counts: counts) { lens in
            var updated = query
            updated.lens = lens
            model.mediaQuery = updated
        }
    }

    /// How many each lens would show. Worked out once per set, not per chip.
    @State private var counts: [MediaLens: Int] = [:]

    private var sources: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(sourceRows) { source in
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
            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Palette.surface)
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if opened != setKey || filtered != query {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if set.items.isEmpty {
            empty
        } else if let results, results.items.isEmpty {
            EmptyState(title: "No photos or videos match this filter", symbol: "line.3.horizontal.decrease")
        } else if let results {
            MediaGrid(
                model: model,
                disk: disk,
                revision: inventory.revision,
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
        EmptyState(
            title: "Nothing here is a photo or a video",
            detail: "The Media tab shows photos and videos in the folder you are looking at."
        )
    }

    // MARK: - Loading

    private func reload() async {
        let key = setKey
        let page = await MediaPage.load(
            key, in: inventory, children: disk.childIndex, table: disk.mediaTable
        )
        guard !Task.isCancelled, key == setKey else { return }
        set = page.set
        roll = page.roll
        libraries = page.libraries
        sourceRows = page.sources
        wholeEvents = page.events
        counts = [:]
        elsewhere = [:]
        filtered = nil
        opened = key
        await filter()
        guard !Task.isCancelled, key == setKey else { return }
        guard !page.set.items.isEmpty else { return }
        let others = await model.prepareTwins(for: .onAnotherDisk, on: disk.identity)
        guard !Task.isCancelled, key == setKey else { return }
        let details = await page.details(
            in: inventory, disk: disk.identity, twins: others ?? Twins.Index(tables: [])
        )
        guard !Task.isCancelled, key == setKey else { return }
        counts = details.counts
        elsewhere = details.elsewhere
        if query.lens == .alsoElsewhere { await filter() }
    }

    private func filter() async {
        guard opened == setKey else { return }
        let key = setKey
        let selected = query
        let output = await MediaPage.filter(
            selected,
            in: inventory,
            set: set,
            events: wholeEvents,
            disk: disk.identity,
            twins: model.twinIndex
        )
        guard !Task.isCancelled, setKey == key, selected == query else { return }
        results = output.results
        events = output.events
        filtered = selected
    }
}

/// Keep every choice reachable without a sideways scroll, even when counts
/// grow to seven digits. The menu always names the active overflow filter.
struct MediaFilters: View {
    let selected: MediaLens
    let counts: [MediaLens: Int]
    let choose: (MediaLens) -> Void

    static let primary: [MediaLens] = [.all, .videos, .photos, .screenshots, .screenRecordings, .bursts]
    static let compact: [MediaLens] = [.all, .videos, .photos]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(Self.primary)
            row(Self.compact)
            row([])
        }
        .padding(.vertical, 1)
    }

    private func row(_ visible: [MediaLens]) -> some View {
        let overflow = MediaLens.allCases.filter { !visible.contains($0) }
        return HStack(spacing: 7) {
            ForEach(visible) { lens in
                LensChip(lens: lens, isOn: selected == lens, count: counts[lens]) { choose(lens) }
            }
            FilterMenu(
                title: visible.isEmpty ? "Filter" : "More filters",
                value: title(for: selected),
                isActive: overflow.contains(selected)
            ) {
                ForEach(overflow) { lens in
                    Button {
                        choose(lens)
                    } label: {
                        if lens == selected {
                            Label(title(for: lens), systemImage: "checkmark")
                        } else {
                            Text(title(for: lens))
                        }
                    }
                    .disabled(lens != .all && (counts[lens] ?? 0) == 0)
                }
            }
        }
        .fixedSize()
    }

    private func title(for lens: MediaLens) -> String {
        guard let count = counts[lens], count > 0 else { return lens.label }
        return "\(lens.label)  \(count.formatted())"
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
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .disabled((count ?? 0) == 0 && lens != .all)
    }
}
