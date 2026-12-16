//
//  SpaceControlTests.swift
//  DiskBopKitTests
//

import AppKit
import SwiftUI
import Testing
@testable import DiskBopCore
@testable import DiskBopKit

@MainActor
@Suite("Native Space controls", .serialized)
struct SpaceControlTests {
    init() { ModelFixtures.useScratchHome() }

    private func buttons(_ view: NSView) -> [NSButton] {
        guard !view.isHidden else { return [] }
        if let button = view as? NSButton { return [button] }
        return view.subviews.flatMap { buttons($0) }
    }

    private func button(_ name: String, in view: NSView) async throws -> NSButton {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        repeat {
            view.layoutSubtreeIfNeeded()
            if let button = buttons(view).first(where: { $0.toolTip == name }) { return button }
            try await Task.sleep(for: .milliseconds(10))
        } while ContinuousClock.now < deadline
        return try #require(buttons(view).first(where: { $0.toolTip == name }), "Missing \(name)")
    }

    @Test("The folder and file ID used by each button follow the displayed rows")
    func gestures() async throws {
        let model = SampleDisks.model()
        let disk = try #require(model.selectedDisk)
        let inventory = try #require(disk.inventory)
        var presented: String?
        let root = SpaceView(model: model, disk: disk, inventory: inventory) { presented = $0 }
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(x: 0, y: 0, width: 1_100, height: 760)
        let window = NSWindow(
            contentRect: host.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        defer { window.contentView = nil }
        window.layoutIfNeeded()
        let footage = try await button("Footage", in: host)
        #expect(footage.accessibilityRole() == .button)
        #expect(footage.accessibilityLabel()?.contains("Footage") == true)
        footage.performClick(nil)
        #expect(inventory.name(of: Int(model.query.scope)) == "Footage")
        let selects = try await button("Selects", in: host)
        let oldFile = try await button("Conference recording.mov", in: host)
        #expect(oldFile.accessibilityRole() == .checkBox)
        #expect(oldFile.accessibilityLabel()?.contains("Conference recording.mov") == true)
        oldFile.performClick(nil)
        #expect(model.review.chosen.first?.path.hasSuffix("/Footage/Conference recording.mov") == true)
        model.review.clear()
        selects.performClick(nil)
        #expect(inventory.name(of: Int(model.query.scope)) == "Selects")
        // The previous view still has a button in hand until the next layout.
        // An event delivered in that interval cannot change the selection.
        oldFile.performClick(nil)
        #expect(model.review.isEmpty)
        // "reel-04-sel-01.mov" also appears in Footage's recursive list.
        // On macOS 15 the old row can remain attached until the next display pass.
        let expected = SpaceRequest.key(
            revision: inventory.revision,
            scope: model.query.scope,
            minimumVisibleBytes: model.settings.minimumVisibleBytes,
            includeHidden: model.settings.showsHiddenFiles
        )
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while presented != expected, ContinuousClock.now < deadline {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(presented == expected)
        let reel = try await button("reel-04-sel-01.mov", in: host)
        reel.performClick(nil)
        #expect(model.review.count == 1)
        #expect(model.review.chosen.first?.path.hasSuffix("/Selects/reel-04-sel-01.mov") == true)
        model.select(.disks)
        reel.performClick(nil)
        #expect(model.review.isEmpty)
    }

    private func table(above view: NSView) -> NSTableView? {
        var current = view.superview
        while let parent = current {
            if let table = parent as? NSTableView { return table }
            current = parent.superview
        }
        return nil
    }

    @Test("Switching between tall columns rebinds rows beyond the viewport")
    func scrolling() async throws {
        func tall(_ name: String) -> SampleDisks.Item {
            .folder(name, (0..<180).map { number in
                .folder("\(name)-\(number)", [
                    .file("piece.bin", Int64(180 - number) * 1_000_000, daysAgo: 200)
                ])
            })
        }
        let inventory = SampleDisks.inventory(items: [tall("First"), tall("Second"), .folder("Empty", [])])
        let model = SampleDisks.model()
        let disk = try #require(model.selectedDisk)
        disk.inventory = inventory
        disk.childIndex = ChildIndex(inventory)
        model.settings.minimumVisibleBytes = 0
        model.runQuery()
        let root = SpaceView(model: model, disk: disk, inventory: inventory)
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(x: 0, y: 0, width: 1_100, height: 660)
        let window = NSWindow(
            contentRect: host.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        defer { window.contentView = nil }
        window.layoutIfNeeded()
        for name in ["First", "Second", "First"] {
            let folder = try await button(name, in: host)
            folder.performClick(nil)
            let first = try await button("\(name)-0", in: host)
            let column = try #require(table(above: first))
            #expect(column.numberOfRows == 180)
            column.scrollRowToVisible(179)
            let bottom = try await button("\(name)-179", in: host)
            bottom.performClick(nil)
            #expect(inventory.name(of: Int(model.query.scope)) == "\(name)-179")
            model.open(folder: 0)
            try await Task.sleep(for: .milliseconds(50))
            host.layoutSubtreeIfNeeded()
        }
        let empty = try await button("Empty", in: host)
        empty.performClick(nil)
        try await Task.sleep(for: .milliseconds(60))
        let notes = buttons(host).filter { $0.accessibilityLabel() == "No folders in here." }
        #expect(notes.count == 1)
        #expect(notes.first?.isEnabled == false)
    }

    @Test("Caches separate each revision, hidden setting, floor and scope")
    func invalidation() async throws {
        let model = SampleDisks.model()
        let disk = try #require(model.selectedDisk)
        let inventory = try #require(disk.inventory)
        let cache = SpaceBoardCache()
        func request(
            _ tree: Inventory,
            scope: Int32 = 0,
            hidden: Bool = false,
            floor: Int64 = 0
        ) -> SpaceRequest {
            SpaceRequest(
                inventory: tree,
                children: disk.childIndex,
                scope: scope,
                minimumVisibleBytes: floor,
                includeHidden: hidden
            )
        }
        let first = request(inventory)
        let original = try #require(cache.board(for: first))
        let top = try #require(original.columns.first?.rows.first?.node)
        #expect(original.columns.count == 1)
        #expect(cache.board(for: request(inventory, scope: top))?.columns.count == 2)
        #expect(cache.board(for: first) == original)
        #expect(cache.board(for: request(inventory, hidden: true))?.key != original.key)
        #expect(cache.board(for: request(inventory, floor: 1 << 60))?.heavy.isEmpty == true)
        let next = request(SampleDisks.inventory())
        #expect(next.children == nil)
        #expect(cache.board(for: next)?.key != original.key)
        let result = await first.read()
        cache.remember(result, for: first)
        #expect(cache.board(for: next)?.key == next.key)
    }
}
