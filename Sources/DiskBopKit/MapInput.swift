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

@MainActor
struct MapTarget {
    let model: AppModel
    let disk: Disk
    let inventory: Inventory
    let tile: Treemap.Tile

    var actions: ItemActions? {
        // A remainder box contains a *subset* of the parent. Its node is
        // useful for navigation only, never for a selection or Trash request.
        guard tile.grouped == 0 else { return nil }
        return ItemActions(model, disk, inventory, tile.node)
    }

    var name: String {
        tile.grouped > 0 ? "\(Count.items(tile.grouped)) grouped" : inventory.name(of: Int(tile.node))
    }

    var openTitle: String {
        if tile.grouped > 0 { return "Show Files" }
        return actions?.canOpen == true ? "Open Folder" : "Show in Finder"
    }

    func open() {
        guard model.selectedDisk === disk, disk.inventory?.revision == inventory.revision else { return }
        if let actions {
            if actions.canOpen { actions.open() } else { actions.reveal() }
        } else if InventoryQuery.isNavigable(tile.node, in: inventory) {
            model.query = FileQuery()
            model.open(folder: tile.node)
            model.tab = .files
        }
    }

    func menu() -> NSMenu? {
        if let actions { return actions.menu(showParent: true) }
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
        let path = target.inventory.path(of: Int(target.tile.node))
        HStack(spacing: 10) {
            Image(systemName: icon)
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

    private var icon: String {
        if target.tile.grouped > 0 { return "square.grid.2x2" }
        return target.inventory.isDirectory(Int(target.tile.node)) ? "folder" : "doc"
    }
}
