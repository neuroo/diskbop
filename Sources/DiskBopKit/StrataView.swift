//
//  StrataView.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

/// When the things here were last changed.
///
/// Bands stacked oldest at the bottom, thickness by size. It answers the
/// question a treemap cannot: not where the bytes are, but how long they have
/// been sitting there. Clicking a band takes you to exactly those files.
struct StrataView: View {

    let model: AppModel
    let disk: Disk
    let revision: UInt64

    @State private var strata = Strata.empty
    /// The rows for the year in view, worked out when it changes rather than
    /// while the view draws.
    @State private var rows: [HeavyRow] = []
    /// Which band the keyboard is on. Arrow keys move between them and Return
    /// opens one, the same way the file list works.
    @State private var focused: Int?

    private struct YearInput: Equatable {
        let revision: UInt64
        let scope: Int32
        let location: FolderLocation
    }
    private struct RowInput: Equatable {
        let input: YearInput
        let band: Int
        let floor: Int64
    }

    @State private var displayed: YearInput?
    @State private var loadedRows: RowInput?

    private var input: YearInput {
        YearInput(
            revision: revision,
            scope: model.query.scope,
            location: FolderLocation(model, disk: disk)
        )
    }

    private var rowInput: RowInput? {
        guard displayed == input, let chosen else { return nil }
        return RowInput(input: input, band: chosen.id, floor: model.settings.minimumVisibleBytes)
    }

    private var visibleRows: RowInput? {
        guard let loadedRows, loadedRows.input.location == input.location,
              loadedRows.band == chosen?.id, loadedRows.floor == model.settings.minimumVisibleBytes
        else { return nil }
        return loadedRows
    }

    private static let yearsWidth: CGFloat = 264

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(Palette.cardEdge)
            if displayed?.location != input.location {
                loading
            } else if strata.bands.isEmpty {
                empty
            } else {
                HStack(spacing: 0) {
                    years
                    Divider().overlay(Palette.cardEdge)
                    if let visibleRows {
                        files(for: visibleRows)
                    } else {
                        loading
                    }
                }
                Divider().overlay(Palette.cardEdge)
                footer
            }
        }
        .task(id: input) {
            let request = input
            guard let inventory = disk.inventory(at: revision) else { return }
            let result = await Self.bands(request, in: inventory, children: disk.childIndex)
            guard !Task.isCancelled, request == input, disk.inventory?.revision == revision else { return }
            if displayed?.location != request.location { focused = nil }
            strata = result
            displayed = request
        }
        .task(id: rowInput) {
            guard let request = rowInput, let chosen, let inventory = disk.inventory(at: revision) else {
                return
            }
            let query = yearQuery(chosen)
            let results = await InventoryQuery.search(
                query, on: inventory, limit: 60, children: disk.childIndex
            )
            guard !Task.isCancelled, request == rowInput, disk.inventory?.revision == revision else { return }
            rows = SpaceColumns.heavyRows(nodes: results.nodes, in: inventory, under: request.input.scope)
            loadedRows = request
        }
    }

    nonisolated private static func bands(
        _ input: YearInput, in inventory: Inventory, children: ChildIndex?
    ) async -> Strata {
        Strata.of(inventory, under: input.scope, children: children, includeHidden: input.location.hidden)
    }

    private var loading: some View {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("When things were last changed")
                .font(.display(16, .semibold))
                .foregroundStyle(Palette.ink)
            Text(subtitle)
                .font(.system(size: 12))
                .foregroundStyle(Palette.inkSoft)
            if strata.isPartial {
                Text("Some folders could not be read, so these are floors.")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.warning)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
    }

    /// One line where there were three. What a file was last changed *is* when
    /// its contents were modified, and saying so twice was the screen
    /// explaining its own title.
    private var subtitle: String {
        if displayed?.location != input.location {
            return "Grouping files by the date they were last modified…"
        }
        let total = strata.isPartial
            ? "At least \(ByteText.short(strata.total))"
            : ByteText.short(strata.total)
        return "\(total) grouped by modification date. Opening a file doesn’t change this date."
    }

    /// The years, as a short list rather than a column of slabs.
    ///
    /// Drawn by height, a disk with one heavy year is two screenfuls of empty
    /// colour with six numbers in it — a lot of window for very little said.
    /// Uniform rows with a bar carry the same comparison in a fifth of the
    /// room, and what the screen does with the rest is show the files
    /// themselves.
    private var years: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(strata.bands) { band in
                    StrataBand(
                        band: band,
                        share: share(of: band),
                        isPartial: strata.isPartial,
                        isChosen: chosen?.id == band.id,
                        width: Self.yearsWidth - 20
                    ) {
                        focused = band.id
                    }
                    .id(band.id)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .frame(width: Self.yearsWidth)
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.upArrow) { move(-1); return .handled }
        .onKeyPress(.downArrow) { move(1); return .handled }
        .onKeyPress(.return) { openFocused(); return .handled }
    }

    /// What is actually in the year somebody picked.
    ///
    /// The screen used to answer "when" and then send you to another tab to
    /// find out "what", which is where its usefulness leaked away. These are
    /// the same rows the Space screen lists, and they tick into the same
    /// review list.
    private func files(for shown: RowInput) -> some View {
        HeavyFiles(
            model: model,
            disk: disk,
            revision: shown.input.revision,
            rows: rows,
            location: "\(shown.band)-\(shown.input.location.path)",
            isCurrent: { current && shown == rowInput },
            title: chosen.map { "Files last changed in \($0.label.lowercased())" }
                ?? "Files by year",
            summary: summary,
            emptyNote: "No files above the minimum size. Adjust it in Browsing settings."
        )
        .frame(maxWidth: .infinity)
    }

    /// The band in view: whichever was picked, or the heaviest year, so the
    /// screen opens on something rather than on an instruction.
    private var chosen: Strata.Band? {
        strata.bands.first { $0.id == focused } ?? strata.bands.max { $0.allocated < $1.allocated }
    }

    private var summary: String {
        guard let chosen else { return "Pick a year." }
        let size = strata.isPartial
            ? ByteText.atLeast(chosen.allocated)
            : ByteText.short(chosen.allocated)
        let share = share(of: chosen)
        let percentage = share < 0.01 ? "under 1%" : "\(Int((share * 100).rounded()))%"
        return "\(size) in \(Count.items(chosen.items)) — \(percentage) of what is here. "
            + "Biggest first."
    }

    private func share(of band: Strata.Band) -> Double {
        guard strata.total > 0 else { return 0 }
        return Double(band.allocated) / Double(strata.total)
    }

    /// The list corresponds to the selected year even if Files had an
    /// unrelated search or kind filter the last time it was open.
    private func yearQuery(_ band: Strata.Band) -> FileQuery {
        var query = FileQuery()
        query.scope = model.query.scope
        query.minimumVisibleBytes = model.settings.minimumVisibleBytes
        query.includeHidden = model.settings.showsHiddenFiles
        query.age = age(of: band)
        return query
    }

    private func age(of band: Strata.Band) -> FileQuery.Age {
        guard let year = band.year else { return .unknown }
        let calendar = Calendar.current
        let from = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) ?? Date()
        let to = calendar.date(from: DateComponents(year: year + 1, month: 1, day: 1)) ?? Date()
        return .between(from: from, to: to)
    }

    private var current: Bool {
        model.selectedDisk === disk && model.tab == .strata
            && displayed == input && disk.inventory?.revision == revision
    }

    private func move(_ offset: Int) {
        guard current, !strata.bands.isEmpty else { return }
        guard let focused, let index = strata.bands.firstIndex(where: { $0.id == focused }) else {
            self.focused = strata.bands.first?.id
            return
        }
        let next = index + offset
        guard strata.bands.indices.contains(next) else { return }
        self.focused = strata.bands[next].id
    }

    private func openFocused() {
        guard let chosen else { return }
        open(chosen)
    }

    private var footer: some View {
        Text(notes.joined(separator: " "))
            .font(.system(size: 11))
            .foregroundStyle(Palette.inkFaint)
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
    }

    /// One line rather than three stacked. Each of these is worth saying and
    /// none of them is worth a paragraph of its own.
    private var notes: [String] {
        var notes = ["Totals include files below the display limit."]
        if strata.cloudOnlyItems > 0 {
            notes.append(strata.cloudOnlyItems == 1
                ? "1 item only in iCloud takes no room here."
                : "\(strata.cloudOnlyItems.formatted()) items only in iCloud take no room here.")
        }
        return notes
    }

    private var empty: some View {
        EmptyState(
            title: "Nothing to stack up here",
            detail: "This location has no files with a size."
        )
    }

    /// Takes the year over to the file list, with its filter set. The files
    /// are on this screen now, so this is for going on to do something the
    /// full list does — sorting another way, or narrowing by kind.
    private func open(_ band: Strata.Band) {
        guard current else { return }
        model.query = yearQuery(band)
        model.tab = .files
        model.runQuery()
    }
}

/// One layer.
///
/// The label sits at the top of the layer, not in the middle of it. Centred,
/// a year holding half the disk is a slab of colour with a line of text
/// floating in the void of it; anchored, a tall layer reads as a labelled
/// stratum and a thin one reads the same way.
/// One year.
///
/// The same shape as every other row in the app now: plain, with the share as
/// a rule underneath. It was a slab whose height was its size, which looked
/// like a section through a disk and read like six numbers spread over two
/// screenfuls.
private struct StrataBand: View {
    let band: Strata.Band
    let share: Double
    /// A floor rather than a total, because something in scope could not be
    /// read.
    var isPartial = false
    var isChosen = false
    let width: CGFloat
    var onChoose: () -> Void

    @State private var isHovering = false

    private static let gauge: CGFloat = 3

    var body: some View {
        Button(action: onChoose) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(band.label)
                        .font(.system(size: 12.5, weight: isChosen ? .semibold : .regular))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(isPartial
                        ? ByteText.atLeast(band.allocated)
                        : ByteText.short(band.allocated))
                        .font(.system(size: 12.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Palette.ink)
                }
                (
                    Text(percentage.map { "\($0)  ·  " } ?? "")
                        .font(.system(size: 11, weight: .medium))
                    + Text(Count.items(band.items)).font(.system(size: 11))
                )
                .monospacedDigit()
                .foregroundStyle(Palette.inkSoft)

                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.track)
                    Capsule()
                        .fill(isChosen ? Palette.accent : Palette.accent.opacity(0.5))
                        .frame(width: max(Self.gauge, width * min(max(share, 0), 1)))
                }
                .frame(width: width, height: Self.gauge)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(width: width + 18, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isChosen ? Palette.accentSoft : (isHovering ? Palette.windowTop : .clear))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityLabel(
            "\(band.label), \(ByteText.short(band.allocated)), "
                + "\(percentage ?? "no room"), \(Count.items(band.items))"
        )
    }

    /// Never rounded to zero while there is anything there: a year with a few
    /// megabytes in it is not none of the disk.
    private var percentage: String? {
        guard share > 0 else { return nil }
        return share < 0.01 ? "<1%" : "\(Int((share * 100).rounded()))%"
    }
}
