//
//  MediaGrid.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

/// The months above the grid, as bars.
///
/// Hatched bars are months an item landed in by its date changed rather than
/// its date taken. The two are never mixed silently: the hatching is the
/// difference, and the legend underneath says so.
struct RollStrip: View {

    let roll: MediaRoll
    let selected: Set<Int>
    var onPick: (Int) -> Void
    /// Shift-click, which selects everything between the last month picked
    /// and this one — the range a trip actually spans.
    var onExtend: (Int) -> Void = { _ in }
    var onClear: () -> Void = {}

    private var tallest: Int64 { roll.months.map(\.allocated).max() ?? 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .bottom, spacing: 2) {
                    ForEach(roll.months) { month in
                        bar(month)
                    }
                }
                .frame(height: 44)
            }
            if roll.months.contains(where: \.isHatched) {
                Text("Striped months hold items with no date taken, filed by the date they "
                    + "were last changed.")
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.inkFaint)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Months")
        .accessibilityValue(value)
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
        .onKeyPress(.escape) { onClear(); return .handled }
    }

    private var value: String {
        guard !selected.isEmpty else { return "All months" }
        let chosen = roll.months.filter { selected.contains($0.key) }
        guard let first = chosen.first, let last = chosen.last else { return "All months" }
        if chosen.count == 1 { return first.label }
        return "\(first.label) to \(last.label)"
    }

    /// Moves the selection one month along, which is what ← and → mean on a
    /// strip of months.
    private func step(_ offset: Int) {
        guard !roll.months.isEmpty else { return }
        guard let current = selected.max(),
              let index = roll.months.firstIndex(where: { $0.key == current }) else {
            onPick(roll.months.last?.key ?? 0)
            return
        }
        let next = index + offset
        guard roll.months.indices.contains(next) else { return }
        onClear()
        onPick(roll.months[next].key)
    }

    private func bar(_ month: MediaRoll.Month) -> some View {
        // An empty month is a gap, and a gap should look like one: a hairline,
        // not a bar too small to read.
        let isEmpty = month.allocated == 0
        let height = isEmpty ? 3 : max(6, CGFloat(month.allocated) / CGFloat(max(tallest, 1)) * 40)
        let isOn = selected.contains(month.key)
        return Button {
            // Shift extends from whatever is already picked; a plain click is
            // one month.
            if NSEvent.modifierFlags.contains(.shift) {
                onExtend(month.key)
            } else {
                onPick(month.key)
            }
        } label: {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(isEmpty
                    ? Palette.inkFaint.opacity(0.25)
                    : (isOn ? Palette.accent : Palette.accent.opacity(month.isHatched ? 0.25 : 0.6)))
                .overlay {
                    if month.isHatched {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .strokeBorder(Palette.accent.opacity(0.7), style: StrokeStyle(
                                lineWidth: 1,
                                dash: [2, 2]
                            ))
                    }
                }
                .frame(width: isEmpty ? 3 : 7, height: height)
        }
        .buttonStyle(.plain)
        .help(month.label)
        .accessibilityLabel(month.label)
    }
}

/// The grid itself, in sections under event headings.
struct MediaGrid: View {

    let model: AppModel
    let disk: Disk
    let revision: UInt64
    let results: MediaResults
    let events: [MediaEvents.Event]
    /// What is already on another disk, by event, worked out once by the
    /// screen that loaded them.
    var elsewhere: [String: String] = [:]
    let cellSize: Double
    let lens: MediaLens

    @State private var thumbnails = Thumbnails()
    @State private var focused: Int32?
    @State private var isShowingDetails = false

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: cellSize, maximum: cellSize * 1.6), spacing: 8)]
    }

    private var inventory: Inventory? {
        guard model.selectedDisk === disk, model.tab == .media else { return nil }
        return disk.inventory(at: revision)
    }

    var body: some View {
        HStack(spacing: 0) {
            if let inventory {
                grid(in: inventory)
                    .focusable()
                    .focusEffectDisabled()
                    .onKeyPress(.leftArrow) { move(-1); return .handled }
                    .onKeyPress(.rightArrow) { move(1); return .handled }
                    .onKeyPress(.space) { toggleChosen(); return .handled }
                    .onKeyPress(.return) { openFocused(); return .handled }
                    .onKeyPress(.delete) { trashFocused(); return .handled }
                    .onKeyPress(KeyEquivalent("y"), phases: .down) { press in
                        guard press.modifiers.contains(.command) else { return .ignored }
                        quickLookFocused()
                        return .handled
                    }
            }
            if isShowingDetails, let focused, let inventory, focused > 0, focused < inventory.count {
                Divider().overlay(Palette.cardEdge)
                MediaDetails(
                    model: model,
                    disk: disk,
                    inventory: inventory,
                    node: focused,
                    thumbnails: thumbnails
                )
            }
        }
        .onKeyPress(KeyEquivalent("i"), phases: .down) { press in
            guard inventory != nil, press.modifiers.contains(.command) else { return .ignored }
            isShowingDetails.toggle()
            return .handled
        }
    }

    private func grid(in inventory: Inventory) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18, pinnedViews: [.sectionHeaders]) {
                if let note = lens.note {
                    Text(note)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.inkFaint)
                        .padding(.horizontal, 24)
                }
                ForEach(events) { event in
                    Section {
                        grid(of: event.nodes, in: inventory)
                    } header: {
                        EventHeading(
                            model: model,
                            disk: disk,
                            event: event,
                            elsewhere: event.ofTotal == nil || event.ofTotal == event.count
                                ? elsewhere[event.id] : nil
                        )
                    }
                }
            }
            .padding(.vertical, 14)
        }
        .onAppear { thumbnails.setSerial(disk.volume.mediaKind == .rotational) }
        .onChange(of: model.underMemoryPressure) { _, low in if low { thumbnails.clear() } }
        .onDisappear { thumbnails.clear() }
        .overlay(alignment: .topTrailing) {
            Button(isShowingDetails ? "Hide info" : "Info") { isShowingDetails.toggle() }
                .buttonStyle(.bopQuiet)
                .keyboardShortcut("i")
                .padding(.trailing, 24)
                .opacity(focused == nil ? 0 : 1)
        }
    }

    /// What this event shows: stack leaders stand in for their members until
    /// the stack is opened.
    private func shown(_ nodes: [Int32]) -> [Int32] {
        guard !results.stacks.isEmpty else { return nodes }
        var hidden: Set<Int32> = []
        for stack in results.stacks where !model.expandedStacks.contains(stack.leader) {
            hidden.formUnion(stack.members.filter { $0 != stack.leader })
        }
        return nodes.filter { !hidden.contains($0) }
    }

    private func grid(of nodes: [Int32], in inventory: Inventory) -> some View {
        LazyVGrid(columns: columns, spacing: 8) {
            ForEach(shown(nodes), id: \.self) { node in
                MediaCell(
                    model: model,
                    disk: disk,
                    inventory: inventory,
                    node: node,
                    size: cellSize,
                    stack: stack(containing: node),
                    thumbnails: thumbnails,
                    isChosen: model.review.contains(node: node, in: inventory),
                    isExpanded: model.expandedStacks.contains(node),
                    onOpenStack: {
                        if model.expandedStacks.contains(node) {
                            model.expandedStacks.remove(node)
                        } else {
                            model.expandedStacks.insert(node)
                        }
                    },
                    onFocus: { focused = node },
                    onInfo: {
                        focused = node
                        isShowingDetails = true
                    }
                )
            }
        }
        .padding(.horizontal, 24)
    }

    private func stack(containing node: Int32) -> MediaGrouping.Stack? {
        results.stacks.first { $0.leader == node }
    }

    // MARK: - Keyboard

    /// The order the grid is actually showing, across every event.
    private var order: [Int32] { events.flatMap { shown($0.nodes) } }

    private func move(_ offset: Int) {
        guard inventory != nil else { return }
        let nodes = order
        guard !nodes.isEmpty else { return }
        guard let focused, let index = nodes.firstIndex(of: focused) else {
            self.focused = nodes.first
            return
        }
        let next = index + offset
        guard nodes.indices.contains(next) else { return }
        self.focused = nodes[next]
    }

    private func toggleChosen() {
        guard let focused, let inventory else { return }
        model.review.toggle(node: focused, in: inventory)
    }

    private func openFocused() {
        guard let focused, inventory != nil else { return }
        model.sift([focused], on: disk, stacks: results.stacks)
    }

    private func trashFocused() {
        guard let focused, !disk.isMap, inventory != nil else { return }
        model.requestTrash([focused])
    }

    /// The system panel, which is what ⌘Y means everywhere else on the Mac.
    private func quickLookFocused() {
        guard let focused, !disk.isMap, let inventory, focused > 0, focused < inventory.count else { return }
        QuickLookPanel.shared.toggle(
            inventory.path(of: Int(focused)),
            isCloudOnly: inventory.flags(of: Int(focused)).contains(.dataless)
        )
    }
}

/// One event, with the sentence that lets somebody act and the three things
/// they can press. None of them preselects anything.
struct EventHeading: View {

    let model: AppModel
    let disk: Disk
    let event: MediaEvents.Event
    /// Never show a whole-event match count for a filtered subset.
    var elsewhere: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(event.title)
                        .font(.display(15, .semibold))
                        .foregroundStyle(Palette.ink)
                    Text(event.subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.inkSoft)
                    if let note = event.groupingNote {
                        Text(note)
                            .font(.system(size: 10))
                            .foregroundStyle(Palette.inkFaint)
                    }
                    if let elsewhere {
                        Text(elsewhere)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Palette.inkSoft)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                actions
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface.opacity(0.94))
    }

    private var actions: some View {
        HStack(spacing: 8) {
            Button("Choose \(event.count)") { model.choose(event.nodes, on: disk) }
                .buttonStyle(.bopQuiet)
            Button("Sift") { model.sift(event.nodes, on: disk) }
                .buttonStyle(.bopQuiet)
            Button("Move to a disk…") { model.offload(event.nodes, on: disk) }
                .buttonStyle(.bopQuiet)
                .disabled(!model.canOffload(from: disk))
        }
        .fixedSize()
    }
}
