//
//  InventoryBoundaryTests.swift
//  DiskBopCoreTests
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore

@Suite("Index boundaries")
struct InventoryBoundaryTests {

    @Test("Startup scans skip the APFS mirror while other Data folders remain visible")
    func startupMirror() throws {
        let options = ScanOptions().scoped(to: "/")
        #expect(options.avoidsDataMirror)
        #expect(!ScanOptions().scoped(to: "/System/Volumes/Data").avoidsDataMirror)
        #expect(!ScanOptions(crossMountPoints: true).scoped(to: "/").avoidsDataMirror)
        let path = EventPath("/").path("/System/Volumes/Data/Users/Example", relative: false)
        #expect(path == "/Users/Example")
        var fixture = try FixtureTree(name: "mirror")
        defer { fixture.remove() }
        try fixture.file("System/Volumes/Data/keep.dat", bytes: 42)
        let local = try DirectoryScanner.scan(root: fixture.root, options: options).get().inventory
        #expect(local.liveCount == 5)

        guard let parent = try? DirectoryHandle.open(path: "/System/Volumes").get() else { return }
        #expect(parent.isSystemVolumes)
        let reader = DirectoryReader(options: options, rootDevice: parent.deviceID ?? 0, token: ScanToken())
        defer { reader.release() }
        var buffers = ScanBuffers()
        var stats = ScanStatistics()
        let status = reader.fill(from: parent, into: &buffers, statistics: &stats)
        guard status == 0 else { return }
        #expect(!buffers.entries.contains { item in
            buffers.names.text(at: Int(item.nameOffset), length: Int(item.nameLength)) == "Data"
        })
    }

    @Test("Repairing one branch preserves the shared coverage warning until the last hole disappears")
    func coverageAfterRemoval() throws {
        var fixture = try FixtureTree(name: "coverage")
        defer { fixture.remove() }
        try fixture.file("a/inner/file", bytes: 42)
        try fixture.file("b/inner/file", bytes: 42)
        var index = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let map = ChildIndex(index)
        let first = try #require(map.node(for: index.rootPath + "/a/inner", in: index))
        let second = try #require(map.node(for: index.rootPath + "/b/inner", in: index))
        index.markUnreadable(Int(first), errorCode: EACCES)
        index.markUnreadable(Int(second), errorCode: EPERM)
        index.markReadable(Int(first))
        #expect(index.flags(of: 0).contains(.incompleteSubtree))
        var children: ChildIndex? = map
        _ = InventoryRefresh.forget(paths: [index.rootPath + "/b"], in: &index, children: &children)
        #expect(index.unreadable.isEmpty)
        #expect(!index.flags(of: 0).contains(.incompleteSubtree))
        #expect(index.liveCount == 4)
    }

    @Test("A missing scan root becomes inaccessible and keeps the previous item totals")
    func missingRoot() throws {
        var fixture = try FixtureTree(name: "root-disappears")
        defer { fixture.remove() }
        try fixture.file("scope/file", bytes: 42)
        let scope = fixture.root.appending(path: "scope")
        var index = try DirectoryScanner.scan(root: scope).get().inventory
        let before = index.totalAllocated
        try FileManager.default.moveItem(at: scope, to: fixture.root.appending(path: "moved"))
        let change = InventoryRefresh.apply(dirtyPaths: [scope.path], to: &index)
        #expect(!index.isCompletelyCovered)
        #expect(index.totalAllocated == before)
        #expect(index.liveCount == 2)
        #expect(change.removed == 0)
    }

    @Test("A wide directory does not set the buffer size for every subsequent folder")
    func wideThenSmall() {
        var buffers = ScanBuffers()
        buffers.entries.reserveCapacity(150_000)
        buffers.names.reserveCapacity(4_000_000)
        buffers.names.append(46)
        let handedOff = buffers
        buffers.reset()
        #expect(buffers.entries.capacity <= 1024)
        #expect(buffers.names.capacity <= 64 * 1024)
        #expect(buffers.names.isEmpty)
        #expect(handedOff.names.first == 46)
        #expect(handedOff.entries.capacity >= 150_000)
    }
    @Test("a wide folder respects the cap including root", arguments: [1, 2, 15, 381, 512, 513, 514])
    func wide(limit: Int) throws {
        var fixture = try FixtureTree(name: "wide-limit")
        defer { fixture.remove() }
        for index in 0..<512 { try fixture.file("leaf-\(index)", bytes: 42) }
        let options = ScanOptions(bufferBytes: 16_384, maximumEntries: limit)
        for scan in [
            try Scan.run(root: fixture.root, options: options).get(),
            try FoundationDirectoryScanner.scan(root: fixture.root, options: options).get()
        ] {
            let count = min(limit, 513)
            #expect(scan.inventory.count == count)
            #expect(scan.statistics.entries == count - 1)
            #expect(scan.inventory.totalLogical == Int64(count - 1) * 42)
            #expect(scan.inventory.unreadable.isEmpty)
            #expect(scan.inventory.isCompletelyCovered == (limit >= 513))
            #expect(scan.reachedEntryLimit == (limit < 513))
            #expect(scan.isUsable)
            for node in 1..<count { #expect(scan.inventory.name(of: node).hasPrefix("leaf-")) }
        }
    }

    @Test("an empty directory at the ceiling does not imply missing entries")
    func exact() throws {
        let fixture = try FixtureTree(name: "ceiling")
        defer { fixture.remove() }
        try FileManager.default.createDirectory(at: fixture.root.appending(path: "empty"),
                                                withIntermediateDirectories: false)
        let result = try Scan.run(root: fixture.root, options: ScanOptions(maximumEntries: 2)).get()
        #expect(result.inventory.count == 2)
        #expect(result.inventory.isCompletelyCovered)
    }

    @Test("a new tree shares the remaining budget without cancelling the watcher")
    func graft() throws {
        var fixture = try FixtureTree(name: "graft-limit")
        defer { fixture.remove() }
        try fixture.file("stay", bytes: 100)
        var inventory = try Scan.run(root: fixture.root).get().inventory
        for index in 0..<200 { try fixture.file("moved/leaf-\(index)", bytes: 10) }
        let token = ScanToken()
        let outcome = InventoryRefresh.apply(
            dirtyPaths: [fixture.root.path()],
            to: &inventory,
            options: ScanOptions(maximumEntries: 15),
            token: token
        )
        #expect(!token.isCancelled)
        #expect(inventory.stoppedEarly)
        #expect(inventory.count == 15)
        #expect(outcome.added == 13)
        #expect(inventory.totalLogical == 220)
    }

    @Test("an incomplete refresh never infers deletion from a partial list")
    func overflow() throws {
        var fixture = try FixtureTree(name: "overflow")
        defer { fixture.remove() }
        try fixture.file("stay", bytes: 100)
        var inventory = try Scan.run(root: fixture.root).get().inventory
        for index in 0..<20 { try fixture.file("leaf-\(index)", bytes: 10) }
        let outcome = InventoryRefresh.apply(
            dirtyPaths: [fixture.root.path()], to: &inventory, options: ScanOptions(maximumEntries: 10)
        )
        #expect(inventory.stoppedEarly)
        #expect(inventory.name(of: 1) == "stay")
        #expect(inventory.totalLogical == 100)
        #expect(outcome.removed == 0)
    }

    @Test("hidden ancestors survive legacy snapshots, new subtrees and direct additions")
    func legacyHidden() throws {
        var fixture = try FixtureTree(name: "legacy-hidden")
        defer { fixture.remove() }
        try fixture.file("visible.log", bytes: 23)
        try fixture.file(".codex/log/logfile.log", bytes: 33)
        var inventory = try Scan.run(root: fixture.root).get().inventory
        for node in 0..<inventory.count { inventory.flags[node] &= ~Inventory.Flags.insideHidden.rawValue }
        let url = fixture.root.appending(path: ".oldindex")
        try InventorySnapshot.write(inventory, to: url)
        inventory = try InventorySnapshot.read(from: url)
        #expect(InventoryQuery.run(FileQuery(), on: inventory).matchCount == 1)
        try fixture.file(".codex/log/more.log", bytes: 50)
        try fixture.file(".codex/log/older/logfile.log", bytes: 100)
        _ = InventoryRefresh.apply(
            dirtyPaths: [fixture.root.appending(path: ".codex/log").path()], to: &inventory
        )
        var query = FileQuery()
        #expect(InventoryQuery.run(query, on: inventory).matchCount == 1)
        query.includeHidden = true
        #expect(InventoryQuery.run(query, on: inventory).matchCount == 4)
    }
}
