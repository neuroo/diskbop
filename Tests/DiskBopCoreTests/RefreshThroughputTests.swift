//
//  RefreshThroughputTests.swift
//  DiskBopCoreTests
//
//  Keeping a disk current, measured: what one changed folder costs against
//  rescanning the tree, and what the parent-to-children map costs to build
//  against what it costs to patch. Building it was the one per-refresh cost
//  that grew with the disk rather than with the change.
//
//      DISKBOP_BENCHMARK=1 swift test -c release \
//          --filter "refreshAgainstRescan|childIndexConstruction"
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore

extension ThroughputTests {

    @Test("refreshing after a change, against rescanning", .enabled(if: isEnabled))
    func refreshAgainstRescan() throws {
        var fixture = try FixtureTree(name: "refresh-bench")
        defer { fixture.remove() }
        print("building \(Self.directories * Self.filesPerDirectory) files…")
        try fixture.grow(
            directories: Self.directories,
            filesPerDirectory: Self.filesPerDirectory,
            bytes: 512
        )

        var inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        print("\n  \(inventory.count.formatted()) entries indexed")

        // What a change actually looks like: one folder, a thousand files.
        let changed = "branch-0/leaf-0"
        for index in 0..<1000 {
            try fixture.file("\(changed)/burst-\(index).dat", bytes: 4096)
        }

        let dirty = [fixture.root.appending(path: changed).path(percentEncoded: false)]
        var carried: ChildIndex?
        let cold = InventoryRefresh.apply(dirtyPaths: dirty, to: &inventory, children: &carried)

        // The same burst again, into a different folder, with the map the
        // first refresh handed back. Same shape of change, same tree — the
        // difference between the two lines is the map.
        let second = "branch-0/leaf-1"
        for index in 0..<1000 {
            try fixture.file("\(second)/burst-\(index).dat", bytes: 4096)
        }
        let warm = InventoryRefresh.apply(
            dirtyPaths: [fixture.root.appending(path: second).path(percentEncoded: false)],
            to: &inventory,
            children: &carried
        )
        let rescan = try DirectoryScanner.scan(root: fixture.root).get()

        print(String(
            format: "  refresh, building the map  %7.2f ms  (%d added, %d directories read)",
            cold.duration * 1000,
            cold.added,
            cold.directoriesRead
        ))
        print(String(
            format: "  refresh, carrying it       %7.2f ms  (%d added, %d directories read)",
            warm.duration * 1000,
            warm.added,
            warm.directoriesRead
        ))
        print(String(
            format: "  rescan                     %7.2f ms  (whole tree)",
            rescan.statistics.duration * 1000
        ))
        #expect(inventory.totalAllocated == rescan.inventory.totalAllocated)
    }

    @Test("writing and reading an index of a million entries", .enabled(if: isEnabled))
    func snapshotRoundTrip() throws {
        let inventory = Self.syntheticInventory(entries: 1_000_000)
        let file = FileManager.default.temporaryDirectory
            .appending(path: "diskbop-bench-\(UUID().uuidString).idx")
        defer { try? FileManager.default.removeItem(at: file) }

        var start = DispatchTime.now()
        try InventorySnapshot.write(inventory, to: file)
        let written = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6

        start = DispatchTime.now()
        let restored = try InventorySnapshot.read(from: file)
        let read = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6

        let size = (try? FileManager.default.attributesOfItem(atPath: file.path))
            .flatMap { $0[.size] as? Int } ?? 0
        print(String(
            format: "\n  1,000,000 entries: write %.1f ms, read %.1f ms, %.1f MB on disk",
            written,
            read,
            Double(size) / 1_048_576
        ))
        #expect(restored.count == inventory.count)
    }

    /// What a refresh used to pay before it had done anything at all, against
    /// what patching the same map costs instead.
    ///
    /// Building it was the one per-refresh cost that grew with the disk rather
    /// than with the change; patching grows with the change, which is the
    /// whole point of the exercise.
    @Test("building the child index, against patching it", .enabled(if: isEnabled))
    func childIndexConstruction() {
        for count in [100_000, 1_000_000, 3_000_000] {
            let inventory = Self.syntheticTree(entries: count)
            var index = ChildIndex(inventory)
            let built = milliseconds { index = ChildIndex(inventory) }

            // A thousand files arriving in one folder: an archive unpacking,
            // or a build writing its products.
            let folder = (1..<inventory.count).last { inventory.isDirectory($0) } ?? 0
            let existing = index.children(of: Int32(folder)).count
            let patched = milliseconds {
                for arrival in 0..<1000 {
                    index.add(Int32(inventory.count + arrival), to: Int32(folder))
                }
            }
            print(String(
                format: "\n  %@ entries: build %6.2f ms, patch %6.2f ms (1,000 into a folder of %d)",
                inventory.count.formatted() as NSString,
                built,
                patched,
                existing
            ))
            #expect(index.children(of: Int32(folder)).count == existing + 1000)
        }
    }
}

extension ThroughputTests {

    /// What a refresh pays before it has read a single directory.
    ///
    /// Nothing is dirty and the map is already built and accounted for, so
    /// every millisecond here is setup that a one-file change pays in full on
    /// a disk of this size. That is the shape of cost worth hunting: it scales
    /// with the disk rather than with what happened.
    @Test("what a refresh costs before it looks at anything", .enabled(if: isEnabled))
    func refreshPreamble() throws {
        for entries in [1_000_000, 3_000_000] {
            var inventory = Self.syntheticInventory(entries: entries)
            var children: ChildIndex? = ChildIndex(inventory)

            // Twice: the first run pays for whatever the allocator does once.
            _ = InventoryRefresh.apply(dirtyPaths: [], to: &inventory, children: &children)
            let outcome = InventoryRefresh.apply(
                dirtyPaths: [], to: &inventory, children: &children
            )
            #expect(outcome.isEmpty)
            print(String(
                format: "  %@ entries, nothing dirty: %6.2f ms of setup",
                entries.formatted() as NSString,
                outcome.duration * 1000
            ))
        }
    }
}
