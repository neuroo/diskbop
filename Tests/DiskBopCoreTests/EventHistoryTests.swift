//
//  EventHistoryTests.swift
//  DiskBopCoreTests
//

import CoreServices
import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore

@Suite("Watching across launches", .serialized)
struct EventHistoryTests {
    @Test("Mounting or ejecting an installer inside the watched root avoids a whole-disk rescan")
    func nestedImages() {
        let image = "/Volumes/Fixture"
        for flag in [kFSEventStreamEventFlagMount, kFSEventStreamEventFlagUnmount] {
            #expect(!FileWatcher.requiresRescan(flags: flag, path: image, root: "/"))
            #expect(FileWatcher.requiresRescan(flags: flag, path: image, root: image))
            let dropped = flag | kFSEventStreamEventFlagMustScanSubDirs
            #expect(FileWatcher.requiresRescan(flags: dropped, path: image, root: "/"))
        }
    }

    @Test("Local index replays missed edits, with no overlapping live watcher")
    func replay() async throws {
        var tree = try FixtureTree(name: "event-replay")
        defer { tree.remove() }
        try tree.file("project/keep", bytes: 42)
        let removed = try tree.file("other/gone", bytes: 852)
        let saved = try Scan.forWatching(root: tree.root).get().inventory
        let marker = try #require(saved.eventCursor)
        let snapshot = tree.root.appending(path: "index")
        try InventorySnapshot.write(saved, to: snapshot)
        let index = try InventorySnapshot.read(from: snapshot)
        #expect(index.eventCursor == marker)
        let exported = try InventorySnapshot.decoded(InventorySnapshot.encoded(saved))
        #expect(exported.eventCursor == nil)
        #expect(await FileWatcher.missedDirectories(in: exported) == nil)

        try tree.file("project/.hidden", bytes: 4_096)
        try FileManager.default.removeItem(at: removed)
        try await Task.sleep(for: .milliseconds(500))
        let paths = try #require(await FileWatcher.missedDirectories(in: index))
        #expect(paths.contains(index.rootPath + "/project"))
        #expect(paths.contains(index.rootPath + "/other"))
        #expect(paths.allSatisfy { $0 == index.rootPath || $0.hasPrefix(index.rootPath + "/") })
        var updated = index
        _ = InventoryRefresh.apply(dirtyPaths: paths, to: &updated)
        let children = ChildIndex(updated)
        #expect(children.node(for: index.rootPath + "/project/.hidden", in: updated) != nil)
        #expect(children.node(for: removed.path, in: updated) == nil)
    }

    @Test("A different root, event database or stale cursor falls back to a scan")
    func stale() throws {
        let start = Date()
        func marker(
            _ number: UInt64 = 10, id: String = "current", node: UInt64 = 7, time: TimeInterval = 0
        ) -> EventCursor {
            EventCursor(event: number, database: id, folder: node, captured: start.addingTimeInterval(time))
        }
        let stored = marker()
        #expect(stored.permitsReplay(now: marker(11)))
        #expect(!stored.permitsReplay(now: marker(9)))
        #expect(!stored.permitsReplay(now: marker(id: "different")))
        #expect(!stored.permitsReplay(now: marker(node: 20)))
        #expect(!stored.permitsReplay(now: marker(time: -1)))
        #expect(!stored.permitsReplay(now: marker(time: 90_000)))
    }

    @Test("Dropping a live watcher releases the callback and owner")
    func stop() throws {
        let tree = try FixtureTree(name: "watch-lifetime")
        defer { tree.remove() }
        weak var previous: FileWatcher?
        for count in 0..<32 {
            let watcher = try #require(FileWatcher(paths: [tree.root.path]) { _ in })
            previous = watcher
            if count.isMultiple(of: 2) { watcher.stop(); watcher.stop() }
        }
        #expect(previous == nil)
    }
}
