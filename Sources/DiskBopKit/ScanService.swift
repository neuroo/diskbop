//
//  ScanService.swift
//  DiskBop
//

import Foundation
import DiskBopCore

/// Runs the scanner somewhere that is not the main thread and not the
/// cooperative pool.
///
/// The scanner blocks: its assembler waits on the workers, and the workers wait
/// on the filesystem. Handing that to `Task.detached` would park one of Swift
/// concurrency's few threads for the length of a scan, so it gets a thread of
/// its own and the `await` gets a continuation.
enum ScanService {

    static func scan(
        root: URL,
        options: ScanOptions,
        token: ScanToken,
        progress: @escaping @Sendable (ScanProgress) -> Void
    ) async -> Result<ScanResult, ScanFailure> {
        await withCheckedContinuation { continuation in
            run(named: "scan", quality: options.quality) {
                continuation.resume(
                    returning: Scan.forWatching(
                        root: root, options: options, token: token, progress: progress
                    )
                )
            }
        }
    }

    /// Applies a set of changed directories to an index and hands back the
    /// updated index, with the parent-to-children map brought along with it.
    /// Both travel by value, so the copies the window is drawing from are
    /// never mutated underneath it.
    ///
    /// If compaction renumbered the index, finish the rebuild here so
    /// restoring the selected folder never builds a map on the UI thread.
    static func refresh(
        _ inventory: Inventory,
        children: ChildIndex?,
        dirtyPaths: [String],
        options: ScanOptions,
        token: ScanToken,
        previousCheck: Date? = nil
    ) async -> RefreshedIndex {
        await withCheckedContinuation { continuation in
            run(named: "refresh", quality: options.quality) {
                var updated = inventory
                var map = children
                let outcome = InventoryRefresh.apply(
                    dirtyPaths: dirtyPaths,
                    to: &updated,
                    children: &map,
                    options: options,
                    token: token,
                    previousCheck: previousCheck
                )
                if map == nil, !token.isCancelled { map = ChildIndex(updated) }
                continuation.resume(
                    returning: RefreshedIndex(inventory: updated, children: map, outcome: outcome)
                )
            }
        }
    }

    /// Built off the main thread: at a million entries it is three linear
    /// passes and about seven milliseconds, which is a dropped frame if it
    /// happens while someone is clicking.
    static func childIndex(of inventory: Inventory) async -> ChildIndex {
        await withCheckedContinuation { continuation in
            run(named: "child-index") {
                continuation.resume(returning: ChildIndex(inventory))
            }
        }
    }

    static func loadIndex(from url: URL) async -> Inventory? {
        await withCheckedContinuation { continuation in
            run(named: "load-index") {
                continuation.resume(returning: try? InventorySnapshot.read(from: url))
            }
        }
    }

    static func prepareIndex(_ inventory: Inventory, to url: URL) async -> InventorySnapshot.Pending? {
        await withCheckedContinuation { continuation in
            run(named: "save-index") {
                continuation.resume(returning: try? InventorySnapshot.prepare(inventory, for: url))
            }
        }
    }

    static func snapshot(of inventory: Inventory, at time: Date) async -> DirectorySnapshot {
        await withCheckedContinuation { continuation in
            run(named: "snapshot") {
                continuation.resume(returning: DirectorySnapshot(of: inventory, takenAt: time))
            }
        }
    }

    static func readCapacity(of url: URL) async -> CapacityReading? {
        await withCheckedContinuation { continuation in
            run(named: "capacity", quality: .userInitiated) {
                continuation.resume(returning: CapacityReader.read(url))
            }
        }
    }

    static func discoverVolumes() async -> (mounted: [DiscoveredVolume], locked: [DiscoveredVolume]) {
        await withCheckedContinuation { continuation in
            run(named: "volumes", quality: .userInitiated) {
                continuation.resume(
                    returning: (VolumeCatalog.mountedVolumes(), VolumeCatalog.unmountedVolumes())
                )
            }
        }
    }

    private static func run(
        named name: String,
        quality: QualityOfService = .utility,
        _ body: @escaping @Sendable () -> Void
    ) {
        ScanThread.start(name, quality: quality, body)
    }
}

/// Keep rapid changes of disk or filter from building several large tables
/// at once. Superseded requests leave the queue without starting work.
actor ComparisonWorker {
    static let shared = ComparisonWorker()

    func table(
        of inventory: Inventory, disk: VolumeIdentity, name: String, lastSeen: Date?
    ) -> Twins.Table? {
        guard !Task.isCancelled else { return nil }
        return Twins.Table(of: inventory, disk: disk, diskName: name, lastSeen: lastSeen)
    }

    func compare(_ left: Inventory, named name: String, with right: Inventory, named other: String)
        -> Twins.Comparison? {
        guard !Task.isCancelled else { return nil }
        return Twins.compare(left, named: name, with: right, named: other)
    }
}
