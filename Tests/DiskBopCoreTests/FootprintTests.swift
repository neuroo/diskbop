//
//  FootprintTests.swift
//  DiskBopCoreTests
//
//  What a scan costs in memory, stage by stage.
//
//  The index is 56.5 bytes an entry and that figure is measured. What the app
//  actually holds while producing one had never been, and a crash report from
//  a two-million-entry disk put it at 5.4 GB of malloc — some forty times what
//  the index it was building comes to.
//
//      DISKBOP_BENCHMARK=1 swift test -c release --filter FootprintTests
//      DISKBOP_SCAN_PATH=/some/big/tree DISKBOP_BENCHMARK=1 swift test -c release --filter FootprintTests
//

import Darwin
import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore

@Suite("What a scan costs in memory", .serialized)
struct FootprintTests {

    nonisolated static let isEnabled = ProcessInfo.processInfo.environment["DISKBOP_BENCHMARK"] != nil

    /// What the kernel says this process is holding, which is the only figure
    /// that catches memory nobody is accounting for.
    ///
    /// `phys_footprint` rather than `resident_size`: it is what the system
    /// charges the process and what a jetsam or a crash report reports, and it
    /// does not move when the page cache does.
    static func footprint(peak: Bool = false) -> Int64 {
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

    private func report(_ label: String, _ bytes: Int64, entries: Int = 0) {
        var line = String(format: "  %-34@ %8.1f MB", label as NSString, Double(bytes) / 1_048_576)
        if entries > 0 {
            line += String(format: "  %6.1f bytes/entry", Double(bytes) / Double(entries))
        }
        print(line)
    }

    /// Whether appending to an index copies it, asked of the buffer itself.
    ///
    /// `InventoryRefresh.apply` takes the index `inout` and appends to its
    /// columns. Appending to arrays nobody else holds writes into the buffers
    /// that are already there; appending to ones another value shares copies
    /// **every column first** — that is what copy-on-write means — to add a
    /// handful of rows.
    ///
    /// Measured by address, not by footprint. Two earlier attempts at this
    /// compared two cases that were both sharing and concluded the opposite;
    /// a buffer either moved or it did not.
    @Test("appending to an index somebody else holds")
    func refreshCopiesWhenShared() throws {
        var fixture = try FixtureTree(name: "footprint-cow")
        defer { fixture.remove() }
        try fixture.file("branch/keep.bin", bytes: 4_096)

        func base(_ inventory: Inventory) -> UInt {
            inventory.parent.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) }
        }

        /// A freshly scanned index is the only reference to its columns —
        /// which is the state the app never has.
        func appendAndSeeIfItMoved(sharing: Bool, round: Int) throws -> Bool {
            for file in 0..<20 {
                try fixture.file("branch/new-\(round)-\(file).dat", bytes: 4_096)
            }
            var working = try Scan.run(root: fixture.root).get().inventory
            let shared: Inventory? = sharing ? working : nil
            var children: ChildIndex? = ChildIndex(working)
            let was = base(working)

            for file in 0..<20 {
                try fixture.file("branch/later-\(round)-\(file).dat", bytes: 4_096)
            }
            let dirty = [fixture.root.appending(path: "branch").path(percentEncoded: false)]
            let outcome = InventoryRefresh.apply(
                dirtyPaths: dirty, to: &working, children: &children
            )
            #expect(outcome.added > 0, "nothing was appended, so nothing was proved")
            _ = shared?.count
            return base(working) != was
        }

        #expect(try !appendAndSeeIfItMoved(sharing: false, round: 1),
                "sole owner: the append should land in the buffer already there")
        #expect(try appendAndSeeIfItMoved(sharing: true, round: 2),
                "one sharer: every column is copied to add twenty rows")
    }

    /// Scanning the same tree again and again, which is what a watched disk
    /// is doing all day.
    ///
    /// One scan does not show the problem. The app's own figures do: 1.7 GB of
    /// `MALLOC_LARGE (empty)` across 38 regions, 1.3 GB of it dirty — free
    /// space the allocator is holding and the system is charging for.
    @Test("scanning the same tree over and over", .enabled(if: Self.isEnabled))
    func repeatedScans() throws {
        let path = ProcessInfo.processInfo.environment["DISKBOP_SCAN_PATH"] ?? "/usr/share"
        let root = URL(filePath: path)
        let baseline = Self.footprint()
        var entries = 0

        for round in 1...6 {
            let result = try Scan.run(root: root).get()
            entries = result.inventory.count
            report("after scan \(round)", Self.footprint() - baseline, entries: entries)
        }
        malloc_zone_pressure_relief(nil, 0)
        report("after handing free pages back", Self.footprint() - baseline, entries: entries)
        print("  \(entries.formatted()) entries")
    }

    /// The index alone, with nothing else alive.
    @Test("what an index of a million entries holds", .enabled(if: Self.isEnabled))
    func indexFootprint() throws {
        let before = Self.footprint()
        var inventory: Inventory? = ThroughputTests.syntheticInventory(entries: 1_000_000)
        let after = Self.footprint()
        let count = inventory?.count ?? 0
        report("one million entries", after - before, entries: count)
        inventory = nil
        report("after letting it go", Self.footprint() - before)
    }

    /// A real scan, stage by stage. This is the one that matters: the index is
    /// what is left at the end, and the question is what was alive on the way
    /// to it.
    @Test("what producing one costs", .enabled(if: Self.isEnabled))
    func scanFootprint() throws {
        let path = ProcessInfo.processInfo.environment["DISKBOP_SCAN_PATH"]
        var fixture: FixtureTree?
        let root: URL
        if let path {
            root = URL(filePath: path)
        } else {
            var tree = try FixtureTree(name: "footprint")
            try tree.grow(directories: 600, filesPerDirectory: 120, bytes: 64)
            fixture = tree
            root = tree.root
        }
        defer { fixture?.remove() }

        let baseline = Self.footprint()
        print("\n  \(root.path(percentEncoded: false))")
        report("before anything", 0)

        nonisolated(unsafe) var peak = baseline
        let watching = ScanToken()
        let watcher = Thread {
            while !watching.isCancelled {
                peak = max(peak, Self.footprint())
                usleep(2_000)
            }
        }
        watcher.start()

        let result = try Scan.run(root: root).get()
        watching.cancel()
        let afterScan = Self.footprint()
        let entries = result.inventory.count

        report("peak during the scan", peak - baseline, entries: entries)
        report("holding the index", afterScan - baseline, entries: entries)

        let children = ChildIndex(result.inventory)
        report("and its child map", Self.footprint() - baseline, entries: entries)

        let file = FileManager.default.temporaryDirectory
            .appending(path: "diskbop-footprint-\(UUID().uuidString).idx")
        defer { try? FileManager.default.removeItem(at: file) }
        // Ten of them, because the app writes the index once a minute for as
        // long as a disk is watched. One write hides the cost; a morning of
        // them is what the crash report caught.
        for _ in 0..<10 { try InventorySnapshot.write(result.inventory, to: file) }
        report("after ten index writes", Self.footprint() - baseline, entries: entries)
        let attributes = try? FileManager.default.attributesOfItem(
            atPath: file.path(percentEncoded: false)
        )
        report("the file itself", Int64((attributes?[.size] as? Int) ?? 0), entries: entries)
        _ = children.children(of: 0)

        // What the allocator is holding that nothing is using.
        malloc_zone_pressure_relief(nil, 0)
        report("after handing free pages back", Self.footprint() - baseline, entries: entries)

        print(String(format: "  %@ entries scanned", entries.formatted() as NSString))
        columns(of: result.inventory)
    }

    /// What each column actually occupies against what it holds.
    ///
    /// A `ContiguousArray` grown by appending keeps whatever capacity the last
    /// doubling gave it, and an index is eleven of them.
    private func columns(of inventory: Inventory) {
        let count = inventory.count
        var used = 0
        var held = 0
        func column(_ label: String, count rows: Int, capacity: Int, stride: Int) {
            used += rows * stride
            held += capacity * stride
            guard capacity > rows else { return }
            let slack = Double(capacity) / Double(max(rows, 1))
            let line = String(
                format: "    %-14@ %10d of %10d  (%.2fx)",
                label as NSString,
                rows,
                capacity,
                slack
            )
            print(line)
        }
        let names = inventory.nameBytes
        column("nameBytes", count: names.count, capacity: names.capacity, stride: 1)
        column("nameOffset", count: count, capacity: inventory.nameOffset.capacity, stride: 4)
        column("nameLength", count: count, capacity: inventory.nameLength.capacity, stride: 2)
        column("parent", count: count, capacity: inventory.parent.capacity, stride: 4)
        column("fileID", count: count, capacity: inventory.fileID.capacity, stride: 8)
        column("logicalSize", count: count, capacity: inventory.logicalSize.capacity, stride: 8)
        column("allocatedSize", count: count, capacity: inventory.allocatedSize.capacity, stride: 8)
        column("modified", count: count, capacity: inventory.modified.capacity, stride: 4)
        column("flags", count: count, capacity: inventory.flags.capacity, stride: 2)
        column("kind", count: count, capacity: inventory.kind.capacity, stride: 1)
        column("descendants", count: count, capacity: inventory.descendants.capacity, stride: 4)
        report("columns, what they hold", Int64(used), entries: count)
        report("columns, what they occupy", Int64(held), entries: count)
        print("    cloneIDs: \(inventory.cloneIDs.count.formatted()) entries")
    }
}
