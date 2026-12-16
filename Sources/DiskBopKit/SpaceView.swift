//
//  SpaceView.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

/// Show ordinary folders within the click's layout pass. The loading state
/// for an expensive request has no buttons from the previous location.
struct SpaceView: View {
    let model: AppModel
    let disk: Disk
    let inventory: Inventory
    var onDisplay: ((String) -> Void)?

    @State private var cache = SpaceBoardCache()
    @State private var loaded: SpaceBoard?

    var body: some View {
        let request = SpaceRequest(
            inventory: inventory,
            children: disk.childIndex,
            scope: model.query.scope,
            minimumVisibleBytes: model.settings.minimumVisibleBytes,
            includeHidden: model.settings.showsHiddenFiles
        )
        let board = cache.board(for: request) ?? (loaded?.key == request.key ? loaded : nil)
        Group {
            if let board {
                SpaceContent(model: model, disk: disk, revision: inventory.revision, board: board)
            } else {
                ProgressView("Preparing folders…").frame(maxWidth: .infinity, maxHeight: .infinity)
                    .task(id: request.key) {
                        let result = await request.read()
                        guard !Task.isCancelled, result.key == request.key,
                              disk.inventory?.revision == inventory.revision else { return }
                        cache.remember(result, for: request)
                        loaded = result
                    }
            }
        }
        .onChange(of: board?.key, initial: true) { _, value in
            if let value { onDisplay?(value) }
        }
    }
}

private struct SpaceContent: View {
    let model: AppModel
    let disk: Disk
    let revision: UInt64
    let board: SpaceBoard

    /// Where the keyboard is in the last column.
    @State private var focused: Int32?
    @FocusState private var trailHasFocus: Bool

    /// Every column the same width, the way Finder's are. A column that sizes
    /// itself to its contents moves the ones beside it every time somebody
    /// opens a folder, and a fixed width is also what lets a row draw its own
    /// share as a bar without a geometry reader per row.
    static let columnWidth: CGFloat = 236

    var body: some View {
        VStack(spacing: 0) {
            if model.query.scope != 0 {
                heading
                Divider().overlay(Palette.cardEdge)
            }
            // Side by side when there is room for it, stacked when there is
            // not. Both halves want the window's full height — the columns
            // are the steering, and four rows of a folder is not enough to
            // steer by — but a pane too narrow for two columns beside the
            // list is worse than a short one, and DiskBop's window goes down
            // to 900 points wide.
            GeometryReader { geometry in
                if geometry.size.width >= Self.sideBySideAt || board.columns.count == 1 {
                    HSplit(single: board.columns.count == 1) { room in
                        trail(width: columnWidth(for: room))
                    } trailing: {
                        heavyFiles
                    }
                } else {
                    VSplit {
                        trail()
                    } bottom: {
                        heavyFiles
                    }
                }
            }
        }
        .onChange(of: board.key) { _, _ in focused = nil }
    }

    private func columnWidth(for room: CGFloat) -> CGFloat {
        switch board.columns.count {
        case 1: max(1, room)
        case 2: max(1, (room - 1) / 2)
        default: Self.columnWidth
        }
    }

    private var inventory: Inventory? {
        guard model.selectedDisk === disk, model.tab == .space,
              let inventory = disk.inventory(at: revision) else { return nil }
        let key = SpaceRequest.key(
            revision: revision,
            scope: model.query.scope,
            minimumVisibleBytes: model.settings.minimumVisibleBytes,
            includeHidden: model.settings.showsHiddenFiles
        )
        return board.key == key ? inventory : nil
    }

    private func folderName(in inventory: Inventory) -> String {
        let scope = Int(board.columns.last?.id ?? 0)
        guard scope > 0, scope < inventory.count else { return inventory.root.lastPathComponent }
        return inventory.name(of: scope)
    }

    /// One line, where every other screen puts its title: what the folder in
    /// view comes to, and what share of the disk that is. The breadcrumbs
    /// above already say where it is, so repeating the name here would be
    /// furniture.
    @ViewBuilder private var heavyFiles: some View {
        if let inventory {
            HeavyFiles(
                model: model,
                disk: disk,
                inventory: inventory,
                rows: board.heavy,
                location: board.key,
                isCurrent: { self.inventory != nil },
                title: "Largest files in \(folderName(in: inventory))",
                summary: summary,
                emptyNote: "No files here match your visibility settings."
            )
        }
    }

    private var summary: String {
        let weight = board.weight
        guard !weight.items.isEmpty else { return "No files to show." }
        let listed = ByteText.short(weight.listedBytes)
        let count = board.heavy.count
        let label = count == 1 ? "1 file" : "\(count) files"
        if weight.isPartial { return "\(listed) across \(label) · Partial scan" }
        if weight.count == count { return "\(listed) across \(label)" }
        let share = min(Int(weight.listedShare * 100), 99)
        return "\(listed) across \(label) · \(share)% of visible file data"
    }

    /// Two columns, the handle, and a list wide enough to read a filename in.
    static let sideBySideAt: CGFloat = twoColumns + handleWidth + 380
    static let twoColumns: CGFloat = columnWidth * 2 + 1
    static let handleWidth: CGFloat = 14

    private var heading: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(headline)
                .font(.display(14, .semibold))
                .foregroundStyle(Palette.ink)
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(Palette.chrome)
    }

    private var headline: String {
        let scope = Int(board.columns.last?.id ?? 0)
        guard let inventory, scope >= 0, scope < inventory.count else { return "" }
        let here = ByteText.short(inventory.allocatedSize[scope])
        guard scope > 0 else { return "\(here) indexed" }
        let whole = inventory.allocatedSize[0]
        if whole == 0 || inventory.stoppedEarly || inventory.flags(of: 0).contains(.incompleteSubtree) {
            return "\(folderName(in: inventory))  ·  \(here) indexed"
        }
        let share = Double(inventory.allocatedSize[scope]) / Double(whole)
        let percent = share.formatted(.percent.precision(.fractionLength(0)))
        return "\(folderName(in: inventory))  ·  \(here)  ·  \(percent) of indexed space"
    }

    private func trail(width: CGFloat = Self.columnWidth) -> some View {
        ScrollViewReader { scroller in
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 0) {
                    ForEach(0..<max(2, board.columns.count), id: \.self) { position in
                        let visible = position < board.columns.count
                        let column = visible ? board.columns[position] : SpaceColumn.placeholder
                        let isLast = column.id == board.columns.last?.id
                        SpaceColumnView(
                            column: column,
                            revision: revision,
                            isLast: isLast,
                            width: width,
                            focused: isLast ? focused : nil,
                            onOpen: { open($0) },
                            actions: { node in inventory.map { ItemActions(model, disk, $0, node) } }
                        )
                        .frame(width: visible ? width : 0, alignment: .leading)
                        .clipped()
                        .opacity(visible ? 1 : 0)
                        .accessibilityHidden(!visible)
                        .allowsHitTesting(visible)
                        if visible, !isLast { Divider().overlay(Palette.cardEdge) }
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
            .background(Palette.surface)
            // A strip scrolled to keep the newest column in view cuts the
            // leftmost one somewhere through its text. Fading it is the
            // difference between "there is more to the left" and a column
            // that looks broken.
            .overlay(alignment: .leading) {
                LinearGradient(
                    colors: [Palette.surface, Palette.surface.opacity(0)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: 22)
                .allowsHitTesting(false)
            }
            .onChange(of: board.columns.last?.id, initial: true) { _, _ in
                guard board.columns.count > 2 else { return }
                scroller.scrollTo(board.columns.count - 1, anchor: .trailing)
            }
        }
        .focusable()
        .focused($trailHasFocus)
        .focusEffectDisabled()
        .onKeyPress(.delete, action: moveFocusedToTrash)
        .onKeyPress(.leftArrow) {
            guard inventory != nil else { return .ignored }
            model.goUp()
            return .handled
        }
        .onKeyPress(.rightArrow) { openFocused(); return .handled }
        .onKeyPress(.return) { openFocused(); return .handled }
        .onKeyPress(.upArrow) { moveFocus(by: -1); return .handled }
        .onKeyPress(.downArrow) { moveFocus(by: 1); return .handled }
    }

    private func open(_ node: Int32) {
        guard inventory != nil else { return }
        if !trailHasFocus { trailHasFocus = true }
        model.open(folder: node)
    }

    private func moveFocusedToTrash() -> KeyPress.Result {
        guard let inventory, let focused,
              board.columns.last?.rows.contains(where: { $0.node == focused }) == true else {
            return .ignored
        }
        let actions = ItemActions(model, disk, inventory, focused)
        guard actions.canMove else { return .ignored }
        actions.move()
        return .handled
    }

    private func openFocused() {
        guard let focused else { return }
        open(focused)
    }

    private func moveFocus(by delta: Int) {
        let rows = board.columns.last?.rows ?? []
        guard inventory != nil, !rows.isEmpty else { return }
        guard let focused, let at = rows.firstIndex(where: { $0.node == focused }) else {
            self.focused = rows.first?.node
            return
        }
        self.focused = rows[min(max(at + delta, 0), rows.count - 1)].node
    }
}

/// Columns above, the big files below, with a handle between them.
///
/// Not a `VStack` with fixed fractions: which half matters depends on what
/// somebody is doing, and a screen that decides that for them is wrong half
/// the time.
/// Columns on the left, the big files on the right, with a handle between.
///
/// Not a `VStack` with fixed fractions: which side matters depends on what
/// somebody is doing, and a screen that decides that for them is wrong half
/// the time.
///
/// Side by side rather than stacked, and the reason is vertical. Stacked, a
/// window of ordinary height left the columns about four rows tall, which is
/// not enough of a folder to steer by — and the columns are the steering. This
/// way both halves get the window's full height, and what they compete for is
/// width, which is the axis a Mac window has to spare.
private struct HSplit<Leading: View, Trailing: View>: View {
    let single: Bool
    @ViewBuilder var leading: (CGFloat) -> Leading
    @ViewBuilder var trailing: Trailing

    /// Remembered for the session, not written down: it is a pointer position,
    /// not a preference.
    @State private var trailingWidth: CGFloat = 420

    private static var minimumTrailing: CGFloat { 380 }

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                let room = geometry.size.width - width(in: geometry) - (single ? 1 : SpaceContent.handleWidth)
                leading(room)
                    .frame(maxWidth: .infinity)
                if single {
                    Divider()
                } else {
                    handle(in: geometry)
                }
                trailing
                    .frame(width: width(in: geometry))
            }
        }
    }

    /// Clamped against the window rather than stored clamped, so shrinking the
    /// window and growing it again gives back the width somebody chose.
    ///
    /// What is held back is two whole columns and the handle. One and a half
    /// columns is worse than one: the half is clipped mid-name and looks like
    /// the layout failed rather than like there is more to scroll to.
    private func width(in geometry: GeometryProxy) -> CGFloat {
        if single { return geometry.size.width * 0.60 }
        let room = geometry.size.width - SpaceContent.twoColumns - SpaceContent.handleWidth
        return min(max(trailingWidth, Self.minimumTrailing), max(room, Self.minimumTrailing))
    }

    private func handle(in geometry: GeometryProxy) -> some View {
        Capsule()
            .fill(Palette.cardEdge)
            .frame(width: 4, height: 42)
            .frame(maxHeight: .infinity)
            .padding(.horizontal, 5)
            .background {
                Palette.surface.overlay(alignment: .leading) {
                    Divider().overlay(Palette.cardEdge)
                }
            }
            .contentShape(Rectangle())
            .onHover { NSCursor.resizeLeftRight.set(); if !$0 { NSCursor.arrow.set() } }
            .gesture(
                DragGesture(coordinateSpace: .named("split"))
                    .onChanged { drag in
                        trailingWidth = max(geometry.size.width - drag.location.x, 0)
                    }
            )
            .coordinateSpace(name: "split")
            .accessibilityLabel("Resize the list of biggest files")
    }
}

/// The same, stacked, for a window too narrow to put them side by side.
private struct VSplit<Top: View, Bottom: View>: View {
    @ViewBuilder var top: Top
    @ViewBuilder var bottom: Bottom

    @State private var bottomHeight: CGFloat = 214

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                top
                    .frame(maxHeight: .infinity)
                handle(in: geometry)
                bottom
                    .frame(height: min(bottomHeight, max(geometry.size.height - 160, 120)))
            }
        }
    }

    private func handle(in geometry: GeometryProxy) -> some View {
        Capsule()
            .fill(Palette.cardEdge)
            .frame(width: 42, height: 4)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background {
                Palette.surface.overlay(alignment: .top) {
                    Divider().overlay(Palette.cardEdge)
                }
            }
            .contentShape(Rectangle())
            .onHover { NSCursor.resizeUpDown.set(); if !$0 { NSCursor.arrow.set() } }
            .gesture(
                DragGesture(coordinateSpace: .named("vsplit"))
                    .onChanged { drag in
                        bottomHeight = max(geometry.size.height - drag.location.y, 120)
                    }
            )
            .coordinateSpace(name: "vsplit")
            .accessibilityLabel("Resize the list of biggest files")
    }
}
