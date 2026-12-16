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
    @MainActor func label(in inventory: Inventory) -> String {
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

    init(model: AppModel, disk: Disk, inventory: Inventory, tile: Treemap.Tile) {
        self.model = model
        self.disk = disk
        scope = disk.scopeID
        revision = inventory.revision
        self.tile = tile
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

    var name: String { inventory.map { tile.label(in: $0) } ?? "" }
    var path: String { inventory?.path(of: Int(tile.node)) ?? "" }

    var icon: String {
        if tile.grouped > 0 { return "square.grid.2x2" }
        return inventory?.isDirectory(Int(tile.node)) == true ? "folder" : "doc"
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

    var body: some View {
        let actions = target.actions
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
            if actions == nil || actions?.canOpen == true || actions?.canReveal == true {
                Button(target.openTitle, action: target.open).buttonStyle(.bopQuiet).fixedSize()
            }
            if let actions, actions.canMove {
                Button(actions.reviewTitle, action: actions.toggleReview).buttonStyle(.bopSoft).fixedSize()
                Button(action: actions.move) {
                    Label(actions.trashTitle, systemImage: "trash")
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
    }
}
