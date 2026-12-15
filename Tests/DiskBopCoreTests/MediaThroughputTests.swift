//
//  MediaThroughputTests.swift
//  DiskBopCoreTests
//
//  The Reel's budgets, measured the same way everything else is.
//
//      DISKBOP_BENCHMARK=1 swift test -c release --filter mediaScreens
//

import Foundation
import Testing
@testable import DiskBopCore

extension ThroughputTests {

    /// The media screens, on a hundred thousand photos and videos — which is
    /// the size every budget in the v4 spec was set at, so the marks below
    /// mean what they say.
    @Test("the media screens", .enabled(if: isEnabled))
    func mediaScreens() {
        reportMachine()
        let inventory = Self.syntheticTree(entries: 1_000_000, mediaShare: 20)
        let children = ChildIndex(inventory)
        var table = MediaTable()
        let camera = table.intern("iPhone 12")
        let now = Int32(Date().timeIntervalSinceReferenceDate)

        var media = 0
        for node in 1..<inventory.count {
            let kind = inventory.fileKind(of: node)
            guard kind == .image || kind == .video else { continue }
            media += 1
            var entry = MediaTable.Entry()
            // Spread over six years, in runs of a few dozen a day, which is
            // what a camera roll looks like.
            entry.taken = now - Int32((media % 2_190) * 86_400) - Int32(media % 900)
            entry.camera = camera
            entry.duration = kind == .video ? Int32(media % 600) : 0
            entry.modified = inventory.modified[node]
            entry.source = [.spotlight]
            table.set(entry, for: inventory.fileID[node])
        }
        print(String(format: "\n  %@ photos and videos", media.formatted() as NSString))

        var set = MediaSet(items: [])
        measure("building the set") { set = MediaSet.of(inventory, children: children, table: table) }
        measure("a lens and a sort", budget: 16) {
            var query = MediaQuery()
            query.lens = .videos
            query.sort = .newestTaken
            _ = set.run(query, in: inventory)
        }
        measure("the roll", budget: 5) { _ = MediaRoll.of(set) }
        measure("the sources table", budget: 5) { _ = MediaSources.of(set, table: table) }
        measure("events") { _ = MediaEvents.of(set, in: inventory, table: table) }
        measure("bursts") { _ = MediaGrouping.bursts(in: set) }
        measure("same shot, other sizes") { _ = MediaGrouping.sameShot(in: set) }
        measure("every lens's count") { _ = set.counts(in: inventory) }
        theWholeScreen(set, inventory: inventory, children: children, table: table)
        // The lifetime peak includes the synthetic inventory. Run this test in
        // its own process to compare two versions with the same workload.
        let peak = Double(FootprintTests.footprint(peak: true)) / 1_048_576
        print(String(format: "  media benchmark process peak %.1f MiB", peak))
    }

    /// What opening the tab costs, and what clicking a chip costs afterwards.
    /// The second must not be the first over again.
    private func theWholeScreen(
        _ set: MediaSet,
        inventory: Inventory,
        children: ChildIndex,
        table: MediaTable
    ) {
        let whole = MediaEvents.of(set, in: inventory, table: table)
        measure("clicking a chip", budget: 16) {
            var query = MediaQuery()
            query.lens = .videos
            let kept = Set(set.run(query, in: inventory).items.map(\.node))
            _ = whole.compactMap { $0.narrowed(to: kept, in: inventory) }
        }
        measure("the whole first paint", budget: 100) {
            let painted = MediaSet.of(inventory, children: children, table: table)
            _ = MediaRoll.of(painted)
            _ = painted.counts(in: inventory)
            _ = MediaEvents.of(painted, in: inventory, table: table)
        }

        let bytes = table.encoded()
        let load = milliseconds { _ = MediaTable(decoding: bytes) }
        let megabytes = String(format: "%.1f MB", Double(bytes.count) / 1_048_576)
        report("media table load", load, budget: 20, note: megabytes)
    }
}
