//
//  ItemActions.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

/// Pin an action to what was on screen at the time the menu opened. A row
/// number alone is not stable across a live refresh, navigation or remount.
@MainActor
struct ItemActions {
    let model: AppModel
    let disk: Disk
    let inventory: Inventory
    let node: Int32
    private let scope: UUID
    private let route: AppModel.Route

    init(_ model: AppModel, _ disk: Disk, _ inventory: Inventory, _ node: Int32) {
        self.model = model
        self.disk = disk
        self.inventory = inventory
        self.node = node
        scope = disk.scopeID
        route = model.route
    }

    var current: Bool {
        guard disk.scopeID == scope, disk.inventory?.revision == inventory.revision,
              model.route == route, !disk.isEjecting, node > 0, Int(node) < inventory.count,
              !inventory.flags(of: Int(node)).contains(.removed) else { return false }
        if case .disk = route { return model.selectedDisk === disk }
        return model.disks.contains { $0 === disk }
    }

    private var skipped: Bool {
        let flags = inventory.flags(of: Int(node))
        return flags.contains(.unreadable) && flags.contains(.directory)
            && flags.isDisjoint(with: [.package, .insidePackage])
    }
    var canOpen: Bool {
        current && (InventoryQuery.isNavigable(node, in: inventory) || (canReveal && skipped))
    }
    var openTitle: String { skipped ? "Choose Folder…" : "Open Folder" }
    var canReveal: Bool { current && !disk.isMap && disk.volume.isMounted && disk.includes(inventory) }

    var canMove: Bool {
        guard current, disk.allowsFileChanges, !model.isTrashing, model.offloadRun == nil else {
            return false
        }
        let target = inventory.reviewableNode(for: Int(node))
        return target > 0 && inventory.fileID[target] != 0
            && !StorageBoundary.isInTrash(inventory.path(of: target))
    }

    var reviewTitle: String {
        model.review.contains(node: node, in: inventory) ? "Remove from Review" : "Add to Review"
    }

    var trashTitle: String {
        if current && inventory.reviewableNode(for: Int(node)) != Int(node) {
            return "Move Enclosing Package to Trash…"
        }
        return "Move to Trash…"
    }

    func reveal() {
        guard canReveal else { return }
        TrashService.reveal(inventory.path(of: Int(node)))
    }

    func open() {
        guard canOpen else { return }
        if model.selectedDisk !== disk { model.open(disk: disk) }
        if model.tab != .space && model.tab != .map && model.tab != .files { model.tab = .files }
        model.open(folder: node)
    }

    func toggleReview() {
        guard canMove else { return }
        if model.selectedDisk !== disk { model.open(disk: disk) }
        model.review.toggle(node: node, in: inventory)
    }

    func move() {
        guard canMove else { return }
        if model.selectedDisk !== disk { model.open(disk: disk) }
        model.requestTrash([node], alwaysConfirm: true)
    }

    func menu(showParent: Bool = false) -> NSMenu? {
        guard current else { return nil }
        let menu = NSMenu()
        if canOpen { menu.addItem(ActionItem(openTitle, "folder", open)) }
        if canReveal { menu.addItem(ActionItem("Show in Finder", "arrow.up.forward.app", reveal)) }
        if canMove {
            menu.addItem(ActionItem(reviewTitle, "checklist", toggleReview))
            menu.addItem(.separator())
            menu.addItem(ActionItem(trashTitle, "trash", move))
        }
        let parent = inventory.parent[Int(node)]
        if showParent, parent > 0,
           let submenu = Self(model, disk, inventory, parent).menu() {
            if menu.numberOfItems > 0 { menu.addItem(.separator()) }
            let title = "Folder “\(inventory.name(of: Int(parent)))”"
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = submenu
            menu.addItem(item)
        }
        return menu.numberOfItems == 0 ? nil : menu
    }
}

@MainActor
final class ActionItem: NSMenuItem {
    private var run: @MainActor () -> Void = {}

    init(_ title: String, _ symbol: String, _ run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        target = self
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { super.init(coder: coder) }

    @objc private func invoke() { run() }
}

struct ItemCommands: View {
    let actions: ItemActions
    var showsOpen = true
    var showsReveal = true
    var onMove: ((ItemActions) -> Void)?

    var body: some View {
        if showsOpen, actions.canOpen {
            Button(actions.openTitle, systemImage: "folder", action: actions.open)
        }
        if showsReveal, actions.canReveal {
            Button("Show in Finder", systemImage: "arrow.up.forward.app", action: actions.reveal)
        }
        if actions.canMove {
            Button(actions.reviewTitle, systemImage: "checklist", action: actions.toggleReview)
            Divider()
            Button(actions.trashTitle, systemImage: "trash", role: .destructive) {
                if let onMove { onMove(actions) } else { actions.move() }
            }
        }
    }
}
