//
//  SpaceRefreshTests.swift
//  DiskBopKitTests
//

import AppKit
import SwiftUI
import Testing
@testable import DiskBopCore
@testable import DiskBopKit

@MainActor
@Suite("Refreshing Space in place", .serialized)
struct SpaceRefreshTests {
    init() { ModelFixtures.useScratchHome() }

    @MainActor
    private final class Browser {
        let model = AppModel(settings: .temporary())
        let disk: Disk
        let host: NSHostingView<FilesView>
        let window: NSWindow

        init(entries: Int) {
            var index = StartupTests.tree(entries: entries)
            index.markUnreadable(41, errorCode: EACCES)
            disk = ModelFixtures.mountedDisk(at: index.root)
            disk.inventory = index
            disk.childIndex = ChildIndex(index)
            model.settings.minimumVisibleBytes = 0
            ModelFixtures.showing(disk, in: model)
            host = NSHostingView(rootView: FilesView(model: model, disk: disk))
            host.frame = NSRect(x: 0, y: 0, width: 1_160, height: 835)
            window = NSWindow(
                contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false
            )
            window.contentView = host
        }

        private func tables(in view: NSView) -> [NSTableView] {
            guard !view.isHidden else { return [] }
            if let table = view as? NSTableView, table.visibleRect.width > 0 { return [table] }
            return view.subviews.flatMap { tables(in: $0) }
        }

        func layout() -> [NSTableView] {
            window.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
            return tables(in: host).sorted {
                $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX
            }
        }

        func cell(in table: NSTableView, row: Int) -> SpaceCell? {
            guard row >= 0, row < table.numberOfRows else { return nil }
            return table.view(atColumn: 0, row: row, makeIfNecessary: false) as? SpaceCell
        }

        func button(in table: NSTableView, row: Int) throws -> NSButton {
            let button = cell(in: table, row: row)?.subviews.compactMap { $0 as? NSButton }.first
            return try #require(button)
        }

        func ready(paneCount: Int = 2) async throws -> [NSTableView] {
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            repeat {
                let panes = layout()
                if panes.count == paneCount, let files = panes.last {
                    let visible = files.rows(in: files.visibleRect)
                    if visible.length > 1, cell(in: files, row: visible.location + 1)?.itemMenu?() != nil {
                        return panes
                    }
                }
                try await Task.sleep(for: .milliseconds(5))
            } while ContinuousClock.now < deadline
            throw Failure.noRows
        }

        enum Failure: Error { case noRows }
    }

    @Test("The current scan's coverage stays above both panes until the next scan finishes")
    func coverage() async throws {
        let page = Browser(entries: 5_000)
        defer { page.window.contentView = nil }
        let panes = try await page.ready()
        let edges = panes.map { $0.convert($0.visibleRect, to: nil).maxY }
        for phase in [Disk.ScanPhase.catchingUp, .reading(entries: 4_000, directory: "Work")] {
            page.disk.phase = phase
            try await Task.sleep(for: .milliseconds(30))
            #expect(page.layout().map { $0.convert($0.visibleRect, to: nil).maxY } == edges)
        }
    }

    @Test("Both scrolled panes stay mounted and checked files stay checked", arguments: [8_000, 220_000])
    func refresh(entries: Int) async throws {
        let page = Browser(entries: entries)
        defer { page.window.contentView = nil }
        let panes = try await page.ready()
        for pane in panes { pane.scrollRowToVisible(27) }
        try await Task.sleep(for: .milliseconds(30))
        _ = page.layout()
        let button = try page.button(in: panes[1], row: 25)
        let cell = try #require(button.superview as? SpaceCell)
        button.performClick(nil)
        try #require(page.model.review.count == 1)
        try await Task.sleep(for: .milliseconds(30))
        _ = page.layout()
        let positions = panes.map(\.visibleRect.minY)
        try #require(positions.allSatisfy { $0 > 100 })
        let before = try #require(button.accessibilityLabel())
        let chosen = try #require(page.model.review.chosen.first)
        page.disk.inventory?.modified[Int(chosen.node)] = Inventory.unknownDate
        page.disk.inventory?.revision &+= 1
        page.model.runQuery()
        #expect(cell.itemMenu?() == nil)
        // Invoke the old control synchronously, without AppKit's click animation.
        #expect(button.sendAction(button.action, to: button.target))
        #expect(page.model.review.count == 1)
        // No suspension before this layout. A background read cannot have
        // installed its answer yet, even if it is already done.
        let pending = page.layout()
        #expect(pending.map(ObjectIdentifier.init) == panes.map(ObjectIdentifier.init))
        #expect(pending.map(\.visibleRect.minY) == positions)
        if entries > 200_000 {
            #expect(cell.itemMenu?() == nil)
            #expect(button.accessibilityLabel() == before)
            #expect(button.accessibilityValue() as? Int == 1)
        }
        let updated = try await page.ready()
        #expect(updated.map(ObjectIdentifier.init) == panes.map(ObjectIdentifier.init))
        #expect(updated.map(\.visibleRect.minY) == positions)
        let checkbox = try page.button(in: updated[1], row: 25)
        #expect(checkbox.accessibilityLabel()?.contains("Unknown date") == true)
        #expect(checkbox.accessibilityValue() as? Int == 1)
        checkbox.performClick(nil)
        #expect(page.model.review.isEmpty)
    }

    @Test("An arrival above the viewport keeps the same rows under the pointer after renumbering")
    func arrival() async throws {
        let page = Browser(entries: 5_000)
        defer { page.window.contentView = nil }
        func replace(extra: Bool) {
            var items: [SampleDisks.Item] = (1...42).map { number in
                .folder("Arts \(number)", [.file("Film \(number)", Int64(number) * 1_000_000, daysAgo: 3)])
            }
            if extra { items.insert(.folder("New", [.file("Arrival", 80_000_000, daysAgo: 0)]), at: 0) }
            let index = SampleDisks.inventory(items: items, root: page.disk.accessURL)
            page.disk.inventory = index
            page.disk.childIndex = ChildIndex(index)
            page.model.runQuery()
        }
        replace(extra: false)
        let panes = try await page.ready()
        for pane in panes { pane.scrollRowToVisible(27) }
        try await Task.sleep(for: .milliseconds(30))
        _ = page.layout()
        let names = try panes.map { try page.button(in: $0, row: 23).toolTip }
        let positions = panes.map { $0.rect(ofRow: 23).minY - $0.visibleRect.minY }
        let oldMenu = try #require(page.cell(in: panes[1], row: 23)?.itemMenu)
        for adding in [true, false] {
            replace(extra: adding)
            let next = try await page.ready()
            let row = adding ? 24 : 23
            let labels = try next.map { try page.button(in: $0, row: row).toolTip }
            #expect(labels == names)
            #expect(next.map { $0.rect(ofRow: row).minY - $0.visibleRect.minY } == positions)
            #expect(oldMenu() == nil)
        }
    }

    @Test("New revisions supersede earlier reads and cannot bring back a removed file")
    func superseded() async throws {
        let page = Browser(entries: 220_000)
        defer { page.window.contentView = nil }
        let panes = try await page.ready()
        let first = try page.button(in: panes[1], row: 0)
        let file = try #require(first.toolTip)
        let tree = try #require(page.disk.inventory)
        let index = try #require((1..<tree.count).first { tree.name(of: $0) == file })
        for _ in 0..<4 {
            page.disk.inventory?.revision &+= 1
            let pending = page.layout()
            #expect(pending.map(ObjectIdentifier.init) == panes.map(ObjectIdentifier.init))
            await Task.yield()
        }
        page.disk.inventory?.markRemoved(index)
        page.disk.inventory?.revision &+= 1
        let updated = try await page.ready()
        let head = try page.button(in: updated[1], row: 0)
        #expect(head.toolTip != file)
    }

    @Test("Changing visibility or access immediately invalidates old actions and replaces both tables")
    func changedAccess() async throws {
        let page = Browser(entries: 220_000)
        defer { page.window.contentView = nil }
        let tree = try #require(page.disk.inventory)
        let children = try #require(page.disk.childIndex)
        let top = try #require(SpaceTrail.heaviest(under: 0, in: tree, children: children).items.first)
        let hidden = tree.name(of: Int(top.node))
        page.disk.inventory?.flags[Int(top.node)] |= Inventory.Flags.hidden.rawValue
        page.model.settings.showsHiddenFiles = true
        let original = try await page.ready()
        let first = try page.button(in: original[1], row: 0)
        try #require(first.toolTip == hidden)
        let priorMenu = try #require(page.cell(in: original[1], row: 0)?.itemMenu)
        try #require(priorMenu() != nil)

        // SwiftUI can defer removing the old views until the next run loop.
        // Check action validity synchronously and the actual rows once ready.
        page.model.settings.showsHiddenFiles = false
        #expect(priorMenu() == nil)
        let filtered = try await page.ready()
        #expect(filtered.allSatisfy { !original.contains($0) })
        let visible = try page.button(in: filtered[1], row: 0)
        #expect(visible.toolTip != hidden)
        let filteredMenu = try #require(page.cell(in: filtered[1], row: 0)?.itemMenu)
        try #require(filteredMenu() != nil)

        // A new grant must invalidate actions even when the index is unchanged.
        page.disk.scopeID = UUID()
        #expect(filteredMenu() == nil)
        let renewed = try await page.ready()
        #expect(renewed.allSatisfy { !filtered.contains($0) })
        let latest = try page.button(in: renewed[1], row: 0)
        #expect(latest.toolTip == visible.toolTip)
        #expect(priorMenu() == nil)
        #expect(filteredMenu() == nil)
        #expect(page.cell(in: renewed[1], row: 0)?.itemMenu?() != nil)
    }

    @Test("The current year and its checked file stay visible while the totals are recomputed")
    func years() async throws {
        let page = Browser(entries: 50_000)
        defer { page.window.contentView = nil }
        page.model.tab = .strata
        let panes = try await page.ready(paneCount: 1)
        let file = try page.button(in: panes[0], row: 1)
        file.performClick(nil)
        try #require(page.model.review.count == 1)
        let name = file.toolTip
        _ = page.layout()
        page.disk.inventory?.revision &+= 1
        let pending = page.layout()
        #expect(pending.first === panes[0])
        #expect((file.superview as? SpaceCell)?.itemMenu?() == nil)
        let updated = try await page.ready(paneCount: 1)
        #expect(updated.first === panes[0])
        let latest = try page.button(in: updated[0], row: 1)
        #expect(latest.toolTip == name)
        #expect(latest.accessibilityValue() as? Int == 1)
    }
}
