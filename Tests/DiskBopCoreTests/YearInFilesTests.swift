//
//  YearInFilesTests.swift
//  DiskBopCoreTests
//

import Foundation
import Testing
@testable import DiskBopCore
import DiskBopFixtures

@Suite("Year in files")
struct YearInFilesTests {

    private func snapshot(_ day: Double, root: Int64, footage: Int64) -> DirectorySnapshot {
        DirectorySnapshot(
            takenAt: Date(timeIntervalSinceReferenceDate: 800_000_000 + day * 86_400),
            rootPath: "/d",
            isPartial: false,
            folders: [
                DirectorySnapshot.Folder(
                    fileID: 1,
                    parentFileID: 0,
                    name: "",
                    allocatedSize: root,
                    logicalSize: root,
                    descendants: 4,
                    flags: Inventory.Flags.directory.rawValue
                ),
                DirectorySnapshot.Folder(
                    fileID: 2,
                    parentFileID: 1,
                    name: "Footage",
                    allocatedSize: footage,
                    logicalSize: footage,
                    descendants: 2,
                    flags: Inventory.Flags.directory.rawValue
                ),
            ]
        )
    }

    @Test("Days that went up and days that went down are counted apart")
    func upAndDown() throws {
        let recap = try #require(YearInFiles.recap(
            snapshots: [
                snapshot(0, root: 100, footage: 10),
                snapshot(1, root: 300, footage: 60),
                snapshot(2, root: 250, footage: 40),
                snapshot(3, root: 400, footage: 90),
            ],
            changes: ChangeLog(),
            inventory: nil
        ))
        #expect(recap.added == 350)
        #expect(recap.removed == 50)
        #expect(recap.net == 300)
        // The biggest single step, not the biggest total.
        #expect(recap.busiest?.bytes == 200)
        #expect(recap.grew?.name == "Footage")
        #expect(recap.grew?.bytes == 80)
    }

    @Test("One day is not a recap")
    func notEnough() {
        #expect(YearInFiles.recap(
            snapshots: [snapshot(0, root: 100, footage: 10)],
            changes: ChangeLog(),
            inventory: nil
        ) == nil)
    }

    @Test("The oldest file and the largest item come from the index itself")
    func fromTheIndex() throws {
        var fixture = try FixtureTree(name: "year-index")
        defer { fixture.remove() }
        let old = Calendar.current.date(from: DateComponents(year: 2011, month: 3, day: 2))
        try fixture.file("old/tax-return.pdf", bytes: 4_000, modified: old)
        try fixture.file("big.mov", bytes: 400_000)
        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory

        #expect(YearInFiles.oldestFile(in: inventory)?.name == "tax-return.pdf")
        #expect(YearInFiles.largestItem(in: inventory)?.name == "big.mov")
    }

    @Test("Items moved to the Trash through DiskBop are counted, and nothing else is")
    func trashed() throws {
        var log = ChangeLog()
        log.append(contentsOf: [
            change(.trashed, name: "one.mov", size: 1_000),
            change(.removed, name: "two.mov", size: 5_000),
            change(.trashed, name: "three.mov", size: 2_000),
        ])
        let recap = try #require(YearInFiles.recap(
            snapshots: [
                snapshot(0, root: 100, footage: 10),
                snapshot(1, root: 200, footage: 20),
            ],
            changes: log,
            inventory: nil
        ))
        #expect(recap.trashed?.name == "2 items")
        #expect(recap.trashed?.bytes == 3_000)
    }

    private func change(_ operation: FileChange.Operation, name: String, size: Int64) -> FileChange {
        FileChange(
            noticedAt: Date(),
            previousCheck: Date(),
            operation: operation,
            fileID: 1,
            parentFileID: 0,
            name: name,
            path: "/d/\(name)",
            allocatedSize: size,
            modified: 0
        )
    }
}
