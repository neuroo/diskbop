//
//  ToolPreparationTests.swift
//  DiskBopKitTests
//

import Foundation
import Testing
import DiskBopCore
@testable import DiskBopKit

@MainActor
@Suite("Reuse indexed AI storage without extra disk walks")
struct ToolPreparationTests {
    @Test("An inspector holds its scan only while open and rejects stale rows and changed grants")
    func inspectionLifetime() throws {
        let model = SampleDisks.toolsModel()
        defer { model.stop() }
        let disk = try #require(model.selectedDisk)
        let scope = disk.scopeID
        let revision = try #require(disk.inventory?.revision)
        var column = try #require(disk.inventory?.nameOffset)
        let inspection = ToolInspection()
        let id = try #require(inspection.open(on: disk, scope: scope, revision: revision))
        #expect(inspection.open(on: disk, scope: scope, revision: revision) == nil)

        disk.inventory = SampleDisks.inventory()
        let next = try #require(disk.inventory)
        #expect(inspection.snapshot?.id == id)
        #expect(inspection.snapshot?.inventory.revision == revision)
        inspection.close()
        #expect(inspection.snapshot == nil)
        let before = column.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) }
        let after = column.withUnsafeMutableBufferPointer { UInt(bitPattern: $0.baseAddress) }
        #expect(before == after)

        #expect(inspection.open(on: disk, scope: scope, revision: next.revision) == nil)
        disk.childIndex = ChildIndex(next)
        #expect(inspection.open(on: disk, scope: scope, revision: revision) == nil)
        disk.scopeID = UUID()
        #expect(inspection.open(on: disk, scope: scope, revision: next.revision) == nil)
        #expect(inspection.open(on: disk, scope: disk.scopeID, revision: next.revision) != nil)
        inspection.close()
    }

    @Test("Opening the view preempts passive analysis and only the active view counts old files")
    func foreground() async throws {
        let model = SampleDisks.toolsModel()
        defer { model.stop() }
        let disk = try #require(model.selectedDisk)
        let index = try #require(disk.inventory)
        let children = try #require(disk.childIndex)
        disk.hasViewedTools = true
        model.prepareTools(for: disk, delay: .seconds(60))
        let pending = try #require(disk.toolTask)
        let loaded = await model.loadTools(on: disk, inventory: index, children: children)
        let report = try #require(loaded)
        #expect(pending.isCancelled)
        await pending.value
        #expect(disk.toolTask == nil)
        #expect(disk.toolEstimate?.bytes == report.bytes)
        #expect(disk.toolEstimate?.candidates == nil)
        let now = Date()
        let bytes = await model.toolCandidates(
            on: disk, inventory: index, children: children, report: report, now: now
        )
        #expect(try #require(bytes) > 0)
        #expect(disk.toolEstimate?.checked == now)
        let next = now.addingTimeInterval(100)
        let again = await model.toolCandidates(
            on: disk, inventory: index, children: children, report: report, now: next
        )
        #expect(again == bytes)
        #expect(disk.toolEstimate?.checked == now)
        let later = now.addingTimeInterval(301)
        _ = await model.toolCandidates(
            on: disk, inventory: index, children: children, report: report, now: later
        )
        #expect(disk.toolEstimate?.checked == later)
        model.prepareTools(for: disk)
        #expect(disk.toolTask == nil)
    }

    @Test("A burst of replacements or a changed label discards the old report and stops the work")
    func invalidate() async throws {
        let model = SampleDisks.toolsModel()
        defer { model.stop() }
        let disk = try #require(model.selectedDisk)
        let first = try #require(disk.inventory)
        let map = try #require(disk.childIndex)
        disk.hasViewedTools = true
        model.prepareTools(for: disk, delay: .seconds(60))
        let pending = try #require(disk.toolTask)
        let second = SampleDisks.inventory(
            named: "Alex",
            items: [.folder("Scratch", [.file("output.bin", 1_000, daysAgo: 40)])],
            root: first.root
        )
        disk.inventory = second
        disk.childIndex = ChildIndex(second)
        #expect(pending.isCancelled)
        await pending.value
        #expect(disk.toolEstimate == nil)
        let stale = await model.loadTools(on: disk, inventory: first, children: map)
        #expect(stale == nil)
        model.prepareTools(for: disk, delay: .zero)
        await disk.toolTask?.value
        #expect(disk.toolEstimate?.bytes == 0)
        disk.toolFolders = [second.rootPath + "/Scratch": "My agent"]
        #expect(disk.toolEstimate == nil)
        model.prepareTools(for: disk, delay: .zero)
        await disk.toolTask?.value
        #expect(disk.tools?.report.tools.first?.name == "My agent")
        #expect(disk.toolEstimate?.bytes == 1_000)
        #expect(disk.toolEstimate?.candidates == nil)
        disk.inventory = nil
        #expect(disk.tools == nil)
        #expect(disk.toolEstimate == nil)
    }

    @Test("No work on capacity-only disks or unauthorised and unvisited external folders")
    func passive() throws {
        let model = SampleDisks.toolsModel()
        defer { model.stop() }
        let local = try #require(model.selectedDisk)
        let index = try #require(local.inventory)
        let external = ModelFixtures.mountedDisk(at: index.root)
        external.inventory = index
        external.childIndex = ChildIndex(index)
        model.prepareTools(for: external)
        #expect(external.toolTask == nil)
        external.accessURL = nil
        external.hasViewedTools = true
        model.prepareTools(for: external)
        #expect(external.toolTask == nil)
        local.inventory = nil
        local.isWatching = true
        local.accessURL = nil
        model.prepareTools(for: local)
        #expect(local.toolTask == nil)
    }
}
