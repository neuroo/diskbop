//
//  AppFootprintTests.swift
//  DiskBopKitTests
//
//  What the app holds around a scan, which is a different question from what
//  the scan holds. A crash report from a two-million-entry disk put the
//  process at 5.4 GB of malloc against an index that comes to about 300 MB.
//
//      DISKBOP_BENCHMARK=1 DISKBOP_SCAN_PATH=/System/Library \
//          swift test -c release --filter AppFootprintTests
//

import Darwin
import AppKit
import Foundation
import SwiftUI
import DiskBopFixtures
import Testing
@testable import DiskBopCore
@testable import DiskBopKit

@MainActor
@Suite("What the app holds around a scan", .serialized)
struct AppFootprintTests {

    nonisolated static let isEnabled = ProcessInfo.processInfo.environment["DISKBOP_BENCHMARK"] != nil

    init() { ModelFixtures.useScratchHome() }

    /// What the kernel charges this process. The Core suite has its own copy;
    /// the two test targets do not see each other, and four lines of Mach call
    /// is not worth a shared target.
    nonisolated static func footprint(peak: Bool = false) -> Int64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return peak ? info.ledger_phys_footprint_peak : Int64(info.phys_footprint)
    }

    private func report(_ label: String, _ bytes: Int64, entries: Int) {
        var line = String(format: "  %-36@ %8.1f MB", label as NSString, Double(bytes) / 1_048_576)
        if entries > 0 {
            line += String(format: "  %6.0f bytes/entry", Double(bytes) / Double(entries))
        }
        print(line)
    }

    /// What the columns of one index occupy, capacity and all.
    nonisolated static func columnBytes(of inventory: Inventory?) -> Int64 {
        guard let inventory else { return 0 }
        var total = inventory.nameBytes.capacity
        total += inventory.nameOffset.capacity * 4
        total += inventory.nameLength.capacity * 2
        total += inventory.parent.capacity * 4
        total += inventory.fileID.capacity * 8
        total += inventory.logicalSize.capacity * 8
        total += inventory.allocatedSize.capacity * 8
        total += inventory.modified.capacity * 4
        total += inventory.flags.capacity * 2
        total += inventory.kind.capacity
        total += inventory.descendants.capacity * 4
        return Int64(total)
    }

    /// What a refresh costs when something else is holding the index.
    ///
    /// `InventoryRefresh.apply` takes the inventory `inout` and appends to its
    /// columns. Appending to an array nobody else holds writes into the buffer
    /// that is already there. Appending to one somebody else holds copies the
    /// whole thing first — that is what copy-on-write means — and on a
    /// two-million-entry disk the whole thing is three hundred megabytes.
    ///
    /// A SwiftUI view that takes `let inventory: Inventory` is somebody else
    /// holding it.
    /// Whether the view tree is what keeps the index before last alive.
    ///
    /// Every screen takes `let inventory: Inventory` — fourteen of them do.
    /// Copies of the same value share their buffers and cost nothing, but a
    /// rendered view holds the generation it was built with, and SwiftUI keeps
    /// the previous one to compare against. Replace the disk's index and those
    /// older buffers stay alive until the tree is rebuilt and let go.
    @Test("a second scan with the screen on it", .enabled(if: Self.isEnabled))
    func aScreenHoldsWhatItWasBuiltWith() async throws {
        var fixture = try FixtureTree(name: "footprint-view")
        defer { fixture.remove() }
        try fixture.grow(directories: 900, filesPerDirectory: 300, bytes: 16)

        func rescan(hosting: Bool) async -> Int64 {
            let model = AppModel(settings: .temporary())
            let disk = ModelFixtures.mountedDisk(at: fixture.root, name: "Held")
            ModelFixtures.showing(disk, in: model)
            await model.scan(disk)

            var window: NSWindow?
            if hosting {
                let hosting = NSHostingView(
                    rootView: FilesView(model: model, disk: disk)
                        .frame(width: 1_280, height: 820)
                )
                hosting.frame = CGRect(x: 0, y: 0, width: 1_280, height: 820)
                let made = NSWindow(
                    contentRect: hosting.frame,
                    styleMask: [.borderless],
                    backing: .buffered,
                    defer: false
                )
                made.contentView = hosting
                made.layoutIfNeeded()
                hosting.layoutSubtreeIfNeeded()
                window = made
            }

            let settled = Self.footprint()
            await model.scan(disk)
            (window?.contentView as? NSView)?.layoutSubtreeIfNeeded()
            let after = Self.footprint() - settled
            window?.contentView = nil
            return after
        }

        let bare = await rescan(hosting: false)
        let shown = await rescan(hosting: true)
        report("a rescan, no screen", bare, entries: 0)
        report("a rescan, screen on it", shown, entries: 0)
    }

    @Test("a refresh while something holds the index", .enabled(if: Self.isEnabled))
    func refreshWhileHeld() async throws {
        var fixture = try FixtureTree(name: "footprint-refresh")
        defer { fixture.remove() }
        try fixture.grow(directories: 900, filesPerDirectory: 300, bytes: 16)

        let model = AppModel(settings: .temporary())
        let disk = ModelFixtures.mountedDisk(at: fixture.root, name: "Refresh")
        ModelFixtures.showing(disk, in: model)
        await model.scan(disk)
        let entries = disk.inventory?.count ?? 0
        let index = Self.columnBytes(of: disk.inventory)
        print("\n  \(entries.formatted()) entries")
        report("one index, in columns", index, entries: entries)

        func churn(_ round: Int) async throws {
            for file in 0..<50 {
                try fixture.file("branch-0/leaf-0/arrival-\(round)-\(file).dat", bytes: 4_096)
            }
            let folder = fixture.root.appending(path: "branch-0/leaf-0")
            model.pendingChanges[disk.identity, default: []]
                .insert(folder.path(percentEncoded: false))
            await model.applyPendingChanges(for: disk.identity)
        }

        let before = Self.footprint()
        for round in 1...5 { try await churn(round) }
        report("five refreshes, nobody holding", Self.footprint() - before, entries: entries)

        // Exactly what a rendered view does: one more reference to the value.
        let held = disk.inventory
        let holding = Self.footprint()
        for round in 6...10 { try await churn(round) }
        report("five more, one holder", Self.footprint() - holding, entries: entries)
        #expect(held != nil)
    }

    @Test("a scan, driven the way the app drives it", .enabled(if: Self.isEnabled))
    func aScanThroughTheModel() async throws {
        let path = ProcessInfo.processInfo.environment["DISKBOP_SCAN_PATH"] ?? "/System/Library"
        let root = URL(filePath: path)

        let baseline = Self.footprint()
        let model = AppModel(settings: .temporary())
        let disk = ModelFixtures.mountedDisk(at: root, name: "Footprint")
        ModelFixtures.showing(disk, in: model)

        nonisolated(unsafe) var peak = baseline
        let watching = ScanToken()
        let watcher = Thread {
            while !watching.isCancelled {
                peak = max(peak, Self.footprint())
                usleep(2_000)
            }
        }
        watcher.start()

        await model.scan(disk)
        watching.cancel()

        let entries = disk.inventory?.count ?? 0
        print("\n  \(path) — \(entries.formatted()) entries")
        report("peak during the scan", peak - baseline, entries: entries)
        report("after it", Self.footprint() - baseline, entries: entries)

        // What one index of this size comes to, measured on its own, so the
        // line above can be read as a multiple of it rather than as a number.
        report("one index of that, in columns", Self.columnBytes(of: disk.inventory), entries: entries)

        _ = model.childIndex(for: disk)
        report("and the child map", Self.footprint() - baseline, entries: entries)

        // Scanning again is what Update files does, and what a watched disk
        // does on its own. If anything holds on to the index it replaces,
        // this is where it shows.
        report("peak through first scan", Self.footprint(peak: true), entries: entries)
        for round in 2...4 {
            await model.scan(disk)
            report("after scan \(round)", Self.footprint() - baseline, entries: entries)
        }
        report("peak through four scans", Self.footprint(peak: true), entries: entries)
    }
}
