//
//  ItemActionTests.swift
//  DiskBopKitTests
//

import AppKit
import DiskBopFixtures
import SwiftUI
import Testing
@testable import DiskBopCore
@testable import DiskBopKit

@MainActor
@Suite("Direct actions on live files", .serialized)
struct ItemActionTests {
    init() {
        ModelFixtures.useScratchHome()
        // Standalone menu tests also need AppKit to dispatch their actions.
        _ = NSApplication.shared
    }

    private struct Live {
        let model: AppModel
        let disk: Disk
        let inventory: Inventory
    }

    private func live(_ root: URL) throws -> Live {
        let disk = ModelFixtures.mountedDisk(at: root, name: "items-\(UUID())")
        disk.isWatching = false
        let model = AppModel(settings: .temporary())
        model.settings.keepsHistory = false
        model.settings.confirmsBeforeTrash = false
        model.trashDestination = ModelFixtures.trash(in: root)
        let inventory = try Scan.run(root: root).get().inventory
        disk.inventory = inventory
        disk.childIndex = ChildIndex(inventory)
        ModelFixtures.showing(disk, in: model)
        model.tab = .map
        return Live(model: model, disk: disk, inventory: inventory)
    }

    private func waitForResult(_ model: AppModel) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while (model.isTrashing || model.lastOutcome == nil) && .now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(!model.isTrashing && model.lastOutcome != nil)
    }

    private func surface(_ root: NSView) -> MapSurface? {
        if let map = root as? MapSurface { return map }
        for child in root.subviews {
            if let map = surface(child) { return map }
        }
        return nil
    }

    private func window(for host: NSView) -> NSWindow {
        NSWindow(
            contentRect: host.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
    }

    @Test("The map stays mounted on refresh and waits for fresh tiles before accepting actions")
    func mapRefresh() async throws {
        var fixture = try FixtureTree(name: "map-refresh")
        defer { fixture.remove() }
        try fixture.file("first.bin", bytes: 30_000)
        try fixture.file("second.bin", bytes: 17_000)
        let live = try live(fixture.root)
        let host = NSHostingView(rootView: FilesView(model: live.model, disk: live.disk))
        host.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        let window = window(for: host)
        window.contentView = host
        defer { window.contentView = nil }
        let point = CGPoint(x: 20, y: 20)
        func ready() async throws -> MapSurface {
            let deadline = ContinuousClock.now.advanced(by: .seconds(4))
            repeat {
                window.layoutIfNeeded()
                host.layoutSubtreeIfNeeded()
                if let view = surface(host), view.context?(point) != nil { return view }
                try await Task.sleep(for: .milliseconds(5))
            } while ContinuousClock.now < deadline
            throw MapFailure.noInteractiveTiles
        }
        let original = try await ready()
        let oldContext = try #require(original.context)
        live.disk.inventory?.revision &+= 1
        window.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        let pending = surface(host)
        #expect(pending === original)
        #expect(pending?.context?(point) == nil)
        let current = try await ready()
        #expect(current === original)
        #expect(oldContext(point) == nil)
        #expect(current.context?(point) != nil)
        #expect(live.model.pendingTrash.isEmpty)
    }

    private enum MapFailure: Error { case noInteractiveTiles }

    @Test("The real Canvas selects on click and targets the contextual click, without any hover")
    func mapCoordinates() async throws {
        var fixture = try FixtureTree(name: "map-coordinates")
        defer { fixture.remove() }
        try fixture.file("first.bin", bytes: 30_000)
        try fixture.file("second.bin", bytes: 17_000)
        let live = try live(fixture.root)
        let model = live.model
        let disk = live.disk
        let inventory = live.inventory
        let host = NSHostingView(rootView: MapView(model: model, disk: disk, revision: inventory.revision))
        host.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        let window = window(for: host)
        window.contentView = host
        defer { window.contentView = nil }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        repeat {
            window.layoutIfNeeded()
            if surface(host) != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        } while ContinuousClock.now < deadline
        let view = try #require(surface(host))
        let tiles = Treemap.tiles(
            of: 0,
            in: inventory,
            children: ChildIndex(inventory),
            frame: .init(left: 0, top: 0, width: view.bounds.width, height: view.bounds.height)
        )
        try #require(tiles.count == 2)
        view.pick?(CGPoint(x: tiles[0].left + 5, y: tiles[0].top + 5), false)
        #expect(model.review.isEmpty && model.pendingTrash.isEmpty)
        let tile = tiles[1]
        let point = CGPoint(x: tile.left + tile.width / 2, y: tile.top + tile.height / 2)
        let click = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown,
            location: view.convert(point,
            to: nil),
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        ))
        let menu = try #require(view.menu(for: click))
        let action = menu.indexOfItem(withTitle: "Move to Trash…")
        try #require(action >= 0)
        menu.performActionForItem(at: action)
        #expect(model.pendingTrash.first?.node == tile.node)
        model.cancelPendingTrash()
        #expect(model.pendingTrash.isEmpty)
        menu.performActionForItem(at: action)
        model.confirmPendingTrash()
        try await waitForResult(model)
        #expect(model.lastOutcome?.moved == [inventory.path(of: Int(tile.node))])
        #expect(FileManager.default.fileExists(atPath: inventory.path(of: Int(tiles[0].node))))
        #expect(disk.inventory?.flags(of: Int(tile.node)).contains(.removed) == true)
    }

    @Test("Moving a folder clears its reviewed descendants and returns to a surviving parent")
    func folderNavigation() async throws {
        var fixture = try FixtureTree(name: "map-folder")
        defer { fixture.remove() }
        try fixture.file("Top/Child/inside", bytes: 10_000)
        try fixture.file("Top/Child/.hidden", bytes: 5_000)
        try fixture.file("Top/Child 2/nearby", bytes: 15_000)
        let live = try live(fixture.root)
        let model = live.model
        let disk = live.disk
        let inventory = live.inventory
        let nodes = Dictionary(uniqueKeysWithValues: (1..<inventory.count).map {
            (inventory.name(of: $0), Int32($0))
        })
        let child = try #require(nodes["Child"])
        let inside = try #require(nodes["inside"])
        let nearby = try #require(nodes["nearby"])
        model.open(folder: child)
        ItemActions(model, disk, inventory, inside).toggleReview()
        ItemActions(model, disk, inventory, nearby).toggleReview()
        #expect(model.review.count == 2)
        let menu = try #require(ItemActions(model, disk, inventory, inside).menu(showParent: true))
        let submenu = try #require(menu.items.last?.submenu)
        let move = submenu.indexOfItem(withTitle: "Move to Trash…")
        try #require(move >= 0)
        submenu.performActionForItem(at: move)
        try #require(model.pendingTrash.count == 1)
        #expect(model.pendingTrash.first?.node == child)
        #expect(model.pendingTrash.first?.isDirectory == true)
        model.confirmPendingTrash()
        try await waitForResult(model)
        #expect(model.lastOutcome?.isCompleteSuccess == true)
        #expect(model.query.scope == nodes["Top"])
        #expect(model.review.chosen.map(\.node) == [nearby])
        #expect(!FileManager.default.fileExists(atPath: inventory.path(of: Int(child))))
        #expect(FileManager.default.fileExists(atPath: inventory.path(of: Int(nearby))))
    }

    private func groupedTarget(_ live: Live, parent: Int32) -> MapTarget {
        let tile = Treemap.Tile(
            node: parent,
            left: 0,
            top: 0,
            width: 100,
            height: 100,
            depth: 1,
            isLeaf: true,
            grouped: 85,
            bytes: 1_000
        )
        return MapTarget(model: live.model, disk: live.disk, inventory: live.inventory, tile: tile)
    }

    @Test("Open menus release the old index and cannot act on a replacement at the same row")
    func replacedIndex() throws {
        var fixture = try FixtureTree(name: "menu-index")
        defer { fixture.remove() }
        try fixture.file("first", bytes: 4_096)

        func openMenus() throws -> (AppModel, (item: NSMenu, group: NSMenu)) {
            let live = try live(fixture.root)
            let menu = try #require(ItemActions(live.model, live.disk, live.inventory, 1).menu())
            let group = try #require(groupedTarget(live, parent: 0).menu())
            return (live.model, (menu, group))
        }

        let (model, menus) = try openMenus()
        let disk = try #require(model.selectedDisk)
        var column = try #require(disk.inventory?.nameOffset)
        let move = menus.item.indexOfItem(withTitle: "Move to Trash…")
        try #require(move >= 0)
        try FileManager.default.moveItem(
            at: fixture.root.appending(path: "first"), to: fixture.root.appending(path: "second")
        )
        disk.inventory = try Scan.run(root: fixture.root).get().inventory
        disk.childIndex = disk.inventory.map(ChildIndex.init)
        menus.item.performActionForItem(at: move)
        menus.group.performActionForItem(at: 0)
        #expect(model.tab == .map)
        #expect(model.pendingTrash.isEmpty)
        #expect(disk.inventory?.name(of: 1) == "second")

        // A retained inventory forces Swift to copy the column on its first mutation.
        let before = column.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) }
        let after = column.withUnsafeMutableBufferPointer { UInt(bitPattern: $0.baseAddress) }
        withExtendedLifetime(menus) { #expect(before == after) }
    }

    @Test("An open menu cannot act through a refresh, a different disk or a new grant")
    func outdated() throws {
        var fixture = try FixtureTree(name: "map-stale")
        defer { fixture.remove() }
        try fixture.file("data", bytes: 4_096)
        try fixture.file(".Trash/old", bytes: 4_096)
        let live = try live(fixture.root)
        let model = live.model
        let disk = live.disk
        let inventory = live.inventory
        let data = try #require((1..<inventory.count).first { inventory.name(of: $0) == "data" })
        let old = try #require((1..<inventory.count).first { inventory.name(of: $0) == "old" })
        #expect(!ItemActions(model, disk, inventory, Int32(old)).canMove)
        #expect(!ItemActions(model, disk, inventory, 0).canMove)
        #expect(!ItemActions(model, disk, inventory, .max).canMove)
        let actions = ItemActions(model, disk, inventory, Int32(data))
        let menu = try #require(actions.menu())
        let index = menu.indexOfItem(withTitle: actions.trashTitle)
        try #require(index >= 0)
        model.select(.disks)
        menu.performActionForItem(at: index)
        #expect(model.pendingTrash.isEmpty)
        model.select(.disk(disk.identity))
        disk.isEjecting = true
        #expect(!actions.canMove)
        disk.isEjecting = false
        disk.inventory = try Scan.run(root: fixture.root).get().inventory
        menu.performActionForItem(at: index)
        #expect(model.pendingTrash.isEmpty)
        disk.inventory = inventory
        disk.scopeID = UUID()
        menu.performActionForItem(at: index)
        #expect(model.pendingTrash.isEmpty)
        disk.volume = ModelFixtures.volume("offline", at: nil)
        #expect(!ItemActions(model, disk, inventory, Int32(data)).canMove)
        #expect(FileManager.default.fileExists(atPath: inventory.path(of: data)))
    }

    @Test("A grouped rectangle never represents its parent for a Trash request")
    func grouped() throws {
        var fixture = try FixtureTree(name: "map-group")
        defer { fixture.remove() }
        try fixture.file("Top/item", bytes: 1_000)
        let live = try live(fixture.root)
        let model = live.model
        let disk = live.disk
        let target = groupedTarget(live, parent: 1)
        #expect(target.actions == nil)
        let menu = try #require(target.menu())
        #expect(menu.items.map(\.title) == ["Show Files"])
        let grant = disk.scopeID
        disk.scopeID = UUID()
        menu.performActionForItem(at: 0)
        #expect(model.tab == .map && model.query.scope == 0)
        disk.scopeID = grant
        menu.performActionForItem(at: 0)
        #expect(model.tab == .files && model.query.scope == 1)
        #expect(model.review.isEmpty && model.pendingTrash.isEmpty)
    }

    @Test("A file replaced after confirmation was requested survives the move")
    func changed() async throws {
        var fixture = try FixtureTree(name: "map-replace")
        defer { fixture.remove() }
        let url = try fixture.file("data.txt", bytes: 5_000)
        let live = try live(fixture.root)
        let model = live.model
        let disk = live.disk
        let inventory = live.inventory
        ItemActions(model, disk, inventory, 1).move()
        try #require(!model.pendingTrash.isEmpty)
        try FileManager.default.moveItem(at: url, to: fixture.root.appending(path: "first"))
        try fixture.file("data.txt", bytes: 5_000)
        model.confirmPendingTrash()
        try await waitForResult(model)
        #expect(model.lastOutcome?.failures.count == 1)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }
}
