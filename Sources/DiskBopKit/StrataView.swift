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
    let inventory: Inventory
    /// The disk's own parent-to-children index. Without it this screen builds
    /// one of its own every time it appears, which on a big disk is ten times
    /// the cost of the pass it is here to do.
    var children: ChildIndex?

    @State private var strata = Strata.empty
    /// Which band the keyboard is on. Arrow keys move between them and Return
    /// opens one, the same way the file list works.
    @State private var focused: Int?

    /// So a thin year is still readable and still clickable.
    private static let minimumHeight: CGFloat = 14

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(Palette.cardEdge)
            if strata.bands.isEmpty {
                empty
            } else {
                bands
                footer
            }
        }
        .task(id: model.query.scope) {
            strata = Strata.of(inventory, under: model.query.scope, children: children)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("When things were last changed")
                .font(.display(16, .semibold))
                .foregroundStyle(Palette.ink)
            Text("Last changed means the file's contents were modified. "
                + "It is not when it was last opened.")
                .font(.system(size: 12))
                .foregroundStyle(Palette.inkSoft)
            if strata.total > 0 {
                Text(strata.isPartial
                    ? "At least \(ByteText.short(strata.total)) in this location."
                    : "\(ByteText.short(strata.total)) in this location.")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.inkSoft)
                    .monospacedDigit()
            }
            if strata.isPartial {
                Text("Some folders could not be read, so these are floors.")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.warning)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
    }

    private var bands: some View {
        GeometryReader { geometry in
            let available = geometry.size.height - 24
            VStack(spacing: 2) {
                ForEach(strata.bands) { band in
                    StrataBand(
                        band: band,
                        height: height(for: band, in: available),
                        tint: tint(for: band),
                        isPartial: strata.isPartial,
                        isFocused: focused == band.id
                    ) {
                        focused = band.id
                        open(band)
                    }
                    .id(band.id)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 12)
        }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.upArrow) { move(-1); return .handled }
        .onKeyPress(.downArrow) { move(1); return .handled }
        .onKeyPress(.return) { openFocused(); return .handled }
    }

    private func move(_ offset: Int) {
        guard !strata.bands.isEmpty else { return }
        guard let focused, let index = strata.bands.firstIndex(where: { $0.id == focused }) else {
            self.focused = strata.bands.first?.id
            return
        }
        let next = index + offset
        guard strata.bands.indices.contains(next) else { return }
        self.focused = strata.bands[next].id
    }

    private func openFocused() {
        guard let focused, let band = strata.bands.first(where: { $0.id == focused }) else { return }
        open(band)
    }

    private func height(for band: Strata.Band, in available: CGFloat) -> CGFloat {
        guard strata.total > 0, available > 0 else { return Self.minimumHeight }
        let share = CGFloat(band.allocated) / CGFloat(strata.total)
        let spacing = CGFloat(max(strata.bands.count - 1, 0)) * 2
        return max(Self.minimumHeight, (available - spacing) * share)
    }

    /// Newest lightest, oldest strongest. Decorative only — every band carries
    /// its year and its size in words.
    private func tint(for band: Strata.Band) -> Color {
        guard band.year != nil, strata.bands.count > 1 else { return Palette.inkFaint }
        let years = strata.bands.compactMap(\.year)
        guard let newest = years.max(), let oldest = years.min(), newest != oldest,
              let year = band.year else { return Palette.accent }
        let age = Double(newest - year) / Double(newest - oldest)
        return Palette.accent.opacity(0.30 + 0.65 * age)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("A folder's date is the newest file inside it, so only files are counted here.")
            if strata.cloudOnlyItems > 0 {
                Text("\(Count.items(strata.cloudOnlyItems)) only in iCloud take no room here.")
            }
            if strata.bands.contains(where: { $0.allocated < strata.total / 100 }) {
                Text("Some years are drawn at minimum height.")
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(Palette.inkFaint)
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Mascot(size: 72)
            Text("Nothing to stack up here")
                .font(.display(16, .semibold))
                .foregroundStyle(Palette.ink)
            Text("This location has no files with a size.")
                .font(.system(size: 13))
                .foregroundStyle(Palette.inkSoft)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }

    /// Clicking a band shows exactly the files in it.
    private func open(_ band: Strata.Band) {
        var query = model.query
        if let year = band.year {
            let calendar = Calendar.current
            let from = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) ?? Date()
            let to = calendar.date(from: DateComponents(year: year + 1, month: 1, day: 1)) ?? Date()
            query.age = .between(from: from, to: to)
        } else {
            query.age = .unknown
        }
        model.query = query
        model.tab = .files
        model.runQuery()
    }
}

private struct StrataBand: View {
    let band: Strata.Band
    let height: CGFloat
    let tint: Color
    /// A floor rather than a total, because something in scope could not be
    /// read.
    var isPartial = false
    var isFocused = false
    var onOpen: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 10) {
                Text(band.label)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                    .frame(width: 96, alignment: .leading)
                Text(isPartial
                    ? ByteText.atLeast(band.allocated)
                    : ByteText.short(band.allocated))
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(Palette.inkSoft)
                Text(Count.items(band.items))
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkFaint)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tint)
                    .overlay {
                        // The unknown-date band is hatched, never merged into
                        // a year and never mistaken for one.
                        if band.year == nil {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(
                                    Palette.inkFaint,
                                    style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                                )
                        }
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                Palette.accent,
                                lineWidth: isHovering || isFocused ? 1.5 : 0
                            )
                    }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityLabel("\(band.label), \(ByteText.short(band.allocated)), \(Count.items(band.items))")
    }
}
