//
//  SpaceList.swift
//  DiskBop
//

import SwiftUI

/// The two panes use the same recycling table. Only visible rows need
/// controls, even in a column containing a thousand folders.
struct SpaceList: NSViewRepresentable {
    enum Content: Equatable {
        case folders(SpaceColumn, focused: Int32?)
        case files([HeavyRow], chosen: Set<Int32>)

        var count: Int {
            switch self {
            case .folders(let column, _):
                column.id < 0 ? 0 : column.rows.count
                    + (column.rows.isEmpty || column.footnote != nil ? 1 : 0)
            case .files(let rows, _): rows.count
            }
        }

        var isPlaceholder: Bool {
            if case .folders(let column, _) = self { return column.id < 0 }
            return false
        }

        func node(at position: Int) -> Int32? {
            guard position >= 0 else { return nil }
            switch self {
            case .folders(let column, _):
                return position < column.rows.count ? column.rows[position].node : nil
            case .files(let rows, _):
                return position < rows.count ? rows[position].node : nil
            }
        }

        var focusedNode: Int32? {
            guard case .folders(_, let focused) = self else { return nil }
            return focused
        }

        var focus: Int? {
            guard case .folders(let column, let focused) = self, let focused else { return nil }
            return column.rows.firstIndex { $0.node == focused }
        }

        /// Paths survive a rescan even when every node has a new number.
        /// Folder names are unique within the column being refreshed.
        func position(of row: Int, from previous: Self) -> Int? {
            switch (self, previous) {
            case let (.folders(next, _), .folders(old, _)) where old.rows.indices.contains(row):
                let name = old.rows[row].name
                if next.rows.indices.contains(row), next.rows[row].name == name { return row }
                return next.rows.firstIndex { $0.name == name }
            case let (.files(next, _), .files(old, _)) where old.indices.contains(row):
                let path = old[row].reviewPath
                if next.indices.contains(row), next[row].reviewPath == path { return row }
                return next.firstIndex { $0.reviewPath == path }
            default:
                return nil
            }
        }

        @MainActor
        func configure(_ view: SpaceCell, at index: Int) {
            switch self {
            case .folders(let column, let focused):
                guard index < column.rows.count else {
                    view.showNote(column.rows.isEmpty ? "No folders in here." : column.footnote ?? "")
                    return
                }
                let row = column.rows[index]
                view.showFolder(row, active: row.node == column.opened, focused: row.node == focused)
            case .files(let rows, let chosen):
                guard rows.indices.contains(index) else { return }
                let row = rows[index]
                view.showFile(row, active: chosen.contains(row.node))
            }
        }
    }

    let content: Content
    let location: String
    let revision: UInt64
    let perform: (Int32) -> Void
    var reveal: ((Int32) -> Void)?
    var actions: ((Int32) -> ItemActions?)?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 5, left: 0, bottom: 14, right: 0)
        let table = SpaceTable()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("item"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.style = .plain
        table.headerView = nil
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.rowHeight = 52
        table.intercellSpacing = .zero
        table.usesAutomaticRowHeights = false
        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        scroll.documentView = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? NSTableView else { return }
        context.coordinator.update(self, in: table)
    }

    /// Keep a single set of actions here, separate from the cells. A row can
    /// be recycled while the pointer is down or a VoiceOver action is queued.
    @MainActor
    final class Coordinator: NSObject, NSTableViewDelegate, NSTableViewDataSource {
        private var list: SpaceList
        private var initial = true

        init(_ value: SpaceList) { list = value }

        func numberOfRows(in tableView: NSTableView) -> Int { list.content.count }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

        func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
            let reuse = NSUserInterfaceItemIdentifier("SpaceCell")
            let cell = tableView.makeView(withIdentifier: reuse, owner: self) as? SpaceCell ?? SpaceCell()
            cell.identifier = reuse
            configure(cell, at: row)
            return cell
        }

        private func configure(_ cell: SpaceCell, at position: Int) {
            let location = list.location
            let revision = list.revision
            let node = list.content.node(at: position)
            cell.itemMenu = { [weak self] in
                guard let self, let node, list.location == location, list.revision == revision,
                      list.content.node(at: position) == node else { return nil }
                return list.actions?(node)?.menu()
            }
            cell.configure(canReveal: list.reveal != nil) { [weak self] showingInFinder in
                guard let self, let node, list.location == location, list.revision == revision,
                      list.content.node(at: position) == node else { return }
                if showingInFinder { list.reveal?(node) } else { list.perform(node) }
            }
            list.content.configure(cell, at: position)
        }

        func update(_ next: SpaceList, in table: NSTableView) {
            // Rebind actions on every new index, but only scroll home when
            // the person actually moved to a different folder.
            let moved = next.location != list.location
            let changed = next.revision != list.revision || next.content != list.content
                || (next.reveal == nil) != (list.reveal == nil)
            let focusMoved = next.content.focusedNode != list.content.focusedNode
            let anchor = !moved && next.revision != list.revision
                ? scrollOrigin(for: next.content, in: table) : nil
            list = next
            guard initial || moved || changed else { return }
            // The second column collapses at the root. Drop its old actions
            // immediately but leave the hidden table's cells available for reuse.
            guard !next.content.isPlaceholder else { return }
            if initial {
                table.reloadData()
                initial = false
            } else {
                if table.numberOfRows != next.content.count { table.noteNumberOfRowsChanged() }
                // A table prefetches just beyond the viewport. Update those
                // rows too, so no old label survives a scroll or resize.
                table.enumerateAvailableRowViews { [self] view, row in
                    guard row >= 0, row < next.content.count,
                          let cell = view.view(atColumn: 0) as? SpaceCell else { return }
                    configure(cell, at: row)
                }
            }
            if focusMoved, let focus = next.content.focus {
                table.scrollRowToVisible(focus)
            } else if moved, next.content.count >= 1 {
                table.scrollRowToVisible(0)
            } else if let anchor {
                table.scroll(anchor)
            }
        }

        /// Stay at the top to see new arrivals. Further down, follow the
        /// common shift of the visible rows. One file changing rank should
        /// never drag the rest of the list along with it.
        private func scrollOrigin(for next: Content, in table: NSTableView) -> NSPoint? {
            let rect = table.visibleRect
            let visible = table.rows(in: rect)
            guard rect.minY > 0, visible.length >= 3 else { return nil }
            let first = visible.location
            let sample = [first, first + visible.length / 2, NSMaxRange(visible) - 1]
            var shifts: Set<Int> = []
            for row in sample {
                guard let position = next.position(of: row, from: list.content) else { continue }
                let shift = position - row
                if !shifts.insert(shift).inserted {
                    guard shift != 0 else { return nil }
                    return NSPoint(x: rect.minX, y: rect.minY + CGFloat(shift) * table.rowHeight)
                }
            }
            return nil
        }
    }
}

/// Arrow keys belong to the folder trail. The two buttons in each row are
/// still standard controls that VoiceOver and keyboard users can activate.
private final class SpaceTable: NSTableView {
    override var acceptsFirstResponder: Bool { false }
    override func keyDown(with event: NSEvent) { nextResponder?.keyDown(with: event) }
}
