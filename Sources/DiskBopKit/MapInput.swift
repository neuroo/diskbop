//
//  MapInput.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

/// One native hit surface over the Canvas. A contextual click is resolved at
/// the actual click point, independently of hover and the previous selection.
struct MapInput: NSViewRepresentable {
    let pick: (CGPoint, Bool) -> Void
    let context: (CGPoint) -> NSMenu?

    func makeNSView(context: Context) -> MapSurface { MapSurface() }

    func updateNSView(_ surface: MapSurface, context: Context) {
        surface.pick = pick
        surface.context = self.context
    }
}

final class MapSurface: NSView {
    var pick: ((CGPoint, Bool) -> Void)?
    var context: ((CGPoint) -> NSMenu?)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            rightMouseDown(with: event)
        } else {
            pick?(convert(event.locationInWindow, from: nil), event.clickCount == 2)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        context?(convert(event.locationInWindow, from: nil))
    }

    override func rightMouseDown(with event: NSEvent) {
        if let menu = menu(for: event) {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        }
    }
}

extension Treemap.Tile {
    func label(in inventory: Inventory) -> String {
        grouped > 0 ? "\(Count.items(grouped)) grouped" : inventory.name(of: Int(node))
    }
}

@MainActor
struct MapTarget {
    private let model: AppModel
    private let disk: Disk
    private let scope: UUID
    private let revision: UInt64
    let tile: Treemap.Tile
    let name: String
    let path: String
    let icon: String
    let fileID: UInt64
    let deviceID: Int32

    init(model: AppModel, disk: Disk, inventory: Inventory, tile: Treemap.Tile) {
        self.model = model
        self.disk = disk
        scope = disk.scopeID
        revision = inventory.revision
        self.tile = tile
        let index = Int(tile.node)
        name = tile.label(in: inventory)
        path = inventory.path(of: index)
        icon = tile.grouped > 0 ? "square.grid.2x2" : inventory.isDirectory(index) ? "folder" : "doc"
        fileID = inventory.fileID[index]
        deviceID = inventory.deviceID
    }

    private var inventory: Inventory? {
        guard model.selectedDisk === disk, model.tab == .map, !disk.isEjecting,
              disk.scopeID == scope, let inventory = disk.inventory(at: revision),
              tile.node >= 0, Int(tile.node) < inventory.count else { return nil }
        return inventory
    }

    var actions: ItemActions? {
        // A remainder box contains a *subset* of the parent. Its node is
        // useful for navigation only, never for a selection or Trash request.
        guard tile.grouped == 0, let inventory else { return nil }
        return ItemActions(model, disk, inventory, tile.node)
    }

    var isRefreshing: Bool {
        disk.scopeID == scope && disk.inventory?.revision != revision
    }

    var openTitle: String {
        if tile.grouped > 0 { return "Show Files" }
        return actions?.canOpen == true ? "Open Folder" : "Show in Finder"
    }

    func open() {
        if let actions {
            if actions.canOpen { actions.open() } else { actions.reveal() }
        } else if tile.grouped > 0, let inventory, InventoryQuery.isNavigable(tile.node, in: inventory) {
            model.query = FileQuery()
            model.open(folder: tile.node)
            model.tab = .files
        }
    }

    func menu() -> NSMenu? {
        if tile.grouped == 0 { return actions?.menu(showParent: true) }
        guard let inventory, InventoryQuery.isNavigable(tile.node, in: inventory) else { return nil }
        let menu = NSMenu()
        menu.addItem(ActionItem(openTitle, "list.bullet", open))
        return menu
    }
}

struct MapSelection: View {
    let target: MapTarget
    let close: () -> Void

    /// Keep the button labels and widths during a redraw. Each press still
    /// resolves the target against the current index before doing anything.
    private struct Controls: Equatable {
        let open: String?
        let review: String?
        let trash: String?

        @MainActor
        init(_ target: MapTarget) {
            let actions = target.actions
            let canOpen = target.tile.grouped > 0 || actions?.canOpen == true || actions?.canReveal == true
            open = canOpen ? target.openTitle : nil
            let canMove = actions?.canMove == true
            review = canMove ? actions?.reviewTitle : nil
            trash = canMove ? actions?.trashTitle : nil
        }
    }

    @State private var previous: Controls?

    var body: some View {
        let controls = (target.isRefreshing ? previous : nil) ?? Controls(target)
        let path = target.path
        HStack(spacing: 10) {
            Image(systemName: target.icon)
                .foregroundStyle(Palette.accent)
                .font(.system(size: 19))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(target.name).font(.display(13, .semibold)).lineLimit(1).truncationMode(.middle)
                    Text(ByteText.short(target.tile.bytes)).monospacedDigit().fixedSize()
                }
                Text(path).font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(Palette.inkSoft)
            }
            .help(path)
            Spacer(minLength: 0)
            if let open = controls.open {
                Button(open, action: target.open).buttonStyle(.bopQuiet).fixedSize()
            }
            if let review = controls.review, let trash = controls.trash {
                Button(review) { target.actions?.toggleReview() }.buttonStyle(.bopSoft).fixedSize()
                Button { target.actions?.move() } label: {
                    Label(trash, systemImage: "trash")
                }
                .buttonStyle(.bopQuiet).fixedSize()
                .keyboardShortcut(.delete, modifiers: .command)
                .help("Review this item before moving it to the Trash (⌘⌫)")
            }
            Button(action: close) {
                Image(systemName: "xmark").frame(width: 20, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Clear selection").accessibilityLabel("Clear selection")
        }
        .font(.system(size: 12))
        .onChange(of: controls, initial: true) { previous = controls }
    }
}
