//
//  ItemActions.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

/// SwiftUI can retain menu actions after dismissal. Resolve a node only in
/// the same revision and access scope, without retaining its index.
@MainActor
struct ItemActions {
    private let model: AppModel
    private let disk: Disk
    private let revision: UInt64
    private let node: Int32
    private let scope: UUID
    private let route: AppModel.Route

    init(_ model: AppModel, _ disk: Disk, _ inventory: Inventory, _ node: Int32) {
        self.model = model
        self.disk = disk
        revision = inventory.revision
        self.node = node
        scope = disk.scopeID
        route = model.route
    }

    private var inventory: Inventory? {
        guard disk.scopeID == scope, let inventory = disk.inventory(at: revision),
              model.route == route, !disk.isEjecting, node > 0, Int(node) < inventory.count,
              !inventory.flags(of: Int(node)).contains(.removed) else { return nil }
        if case .disk = route { return model.selectedDisk === disk ? inventory : nil }
        return model.disks.contains { $0 === disk } ? inventory : nil
    }

    private var skipped: Bool {
        guard let inventory else { return false }
        let flags = inventory.flags(of: Int(node))
        return flags.contains(.unreadable) && flags.contains(.directory)
            && flags.isDisjoint(with: [.package, .insidePackage])
    }

    var canOpen: Bool {
        guard let inventory else { return false }
        return InventoryQuery.isNavigable(node, in: inventory) || (canReveal && skipped)
    }

    var openTitle: String { skipped ? "Choose Folder…" : "Open Folder" }

    var canReveal: Bool {
        guard let inventory else { return false }
        return !disk.isMap && disk.volume.isMounted && disk.includes(inventory)
    }

    var canMove: Bool {
        guard let inventory, disk.allowsFileChanges, !model.isTrashing, model.offloadRun == nil else {
            return false
        }
        let target = inventory.reviewableNode(for: Int(node))
        return target > 0 && inventory.fileID[target] != 0
            && !StorageBoundary.isInTrash(inventory.path(of: target))
    }

    var reviewTitle: String {
        if let inventory, model.review.contains(node: node, in: inventory) { return "Remove from Review" }
        return "Add to Review"
    }

    var trashTitle: String {
        if let inventory, inventory.reviewableNode(for: Int(node)) != Int(node) {
            return "Move Enclosing Package to Trash…"
        }
        return "Move to Trash…"
    }

    func reveal() {
        guard canReveal, let inventory else { return }
        TrashService.reveal(inventory.path(of: Int(node)))
    }

    func open() {
        guard canOpen else { return }
        if model.selectedDisk !== disk { model.open(disk: disk) }
        if model.tab != .space && model.tab != .map && model.tab != .files { model.tab = .files }
        model.open(folder: node)
    }

    func toggleReview() {
        guard canMove, let inventory else { return }
        if model.selectedDisk !== disk { model.open(disk: disk) }
        model.review.toggle(node: node, in: inventory)
    }

    func move() {
        guard canMove else { return }
        if model.selectedDisk !== disk { model.open(disk: disk) }
        model.requestTrash([node], alwaysConfirm: true)
    }

    func menu(showParent: Bool = false) -> NSMenu? {
        guard let inventory else { return nil }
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
