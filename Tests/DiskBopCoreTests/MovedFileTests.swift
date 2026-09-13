//
//  MovedFileTests.swift
//  DiskBopCoreTests
//

import Foundation
import Testing
@testable import DiskBopCore
import DiskBopFixtures

@Suite("A file that moved")
struct MovedFileTests {

    @Test("A move inside one refresh is one event, not a disappearance")
    func oneEvent() throws {
        var fixture = try FixtureTree(name: "moved")
        defer { fixture.remove() }
        try fixture.file("Downloads/reel.mov", bytes: 40_000)
        _ = try fixture.directory("Archive")

        var inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let from = fixture.root.appending(path: "Downloads/reel.mov")
        let to = fixture.root.appending(path: "Archive/reel.mov")
        try FileManager.default.moveItem(at: from, to: to)

        let outcome = InventoryRefresh.apply(
            dirtyPaths: [
                fixture.root.appending(path: "Downloads").path(percentEncoded: false),
                fixture.root.appending(path: "Archive").path(percentEncoded: false),
            ],
            to: &inventory
        )

        let moves = outcome.changes.filter { $0.operation == .moved }
        #expect(moves.count == 1)
        let move = try #require(moves.first)
        #expect(move.name == "reel.mov")
        #expect(move.movedTo?.hasSuffix("Archive/reel.mov") == true)
        #expect(move.path.hasSuffix("Downloads/reel.mov"))

        // And it is reported once: neither half is left behind.
        #expect(!outcome.changes.contains { $0.operation == .added && $0.name == "reel.mov" })
        #expect(!outcome.changes.contains { $0.operation == .removed && $0.name == "reel.mov" })

        // "Where did it go" is answered by the same list as "what went".
        var log = ChangeLog()
        log.append(contentsOf: outcome.changes)
        #expect(log.disappeared().contains { $0.operation == .moved })
    }

    @Test("A file that really went is still a disappearance")
    func stillGone() throws {
        var fixture = try FixtureTree(name: "gone")
        defer { fixture.remove() }
        try fixture.file("Downloads/reel.mov", bytes: 40_000)

        var inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        try FileManager.default.removeItem(
            at: fixture.root.appending(path: "Downloads/reel.mov")
        )
        let outcome = InventoryRefresh.apply(
            dirtyPaths: [fixture.root.appending(path: "Downloads").path(percentEncoded: false)],
            to: &inventory
        )
        #expect(outcome.changes.filter { $0.operation == .removed }.count == 1)
        #expect(outcome.changes.allSatisfy { $0.operation != .moved })
    }

    @Test("Where a move went survives being written out and read back")
    func throughTheLog() {
        var log = ChangeLog()
        log.append(contentsOf: [
            FileChange(
                noticedAt: Date(),
                previousCheck: Date(),
                operation: .moved,
                fileID: 7,
                parentFileID: 1,
                name: "reel.mov",
                path: "/d/Downloads/reel.mov",
                allocatedSize: 40_000,
                modified: 0,
                movedTo: "/d/Archive/reel.mov"
            ),
        ])
        let read = ChangeLog(decoding: log.encoded())
        #expect(read.records.first?.operation == .moved)
        #expect(read.records.first?.movedTo == "/d/Archive/reel.mov")
    }
}
