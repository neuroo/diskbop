//
//  TrashRequestTests.swift
//  DiskBopKitTests
//
//  Asking for something to go to the Trash, and what has to be true before it
//  does. Nothing here moves a file without a confirmation the person gave for
//  the disk they are actually looking at.
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore
@testable import DiskBopKit

@Suite("Asking to Trash")
struct TrashRequestTests {

    init() { ModelFixtures.useScratchHome() }

    @MainActor
    private func mountedDisk(at root: URL, name: String = "Audit") -> Disk {
        ModelFixtures.mountedDisk(at: root, name: name)
    }

    @MainActor
    private func showing(_ disk: Disk, in model: AppModel) {
        ModelFixtures.showing(disk, in: model)
    }

    /// A question about one disk's files has no answer on another's. Asking,
    /// switching disks and then confirming used to move the right files and
    /// book the removal against the wrong index — two disks wrong from one
    /// click, and nothing on screen to say so.
    @MainActor
    @Test("a confirmation does not survive changing disks")
    func trashConfirmationBelongsToItsDisk() async throws {
        var fixture = try FixtureTree(name: "model-trash-switch")
        defer { fixture.remove() }
        try fixture.file("doomed.bin", bytes: 900_000)

        let model = AppModel(settings: .temporary())
        model.trashDestination = ModelFixtures.trash(in: fixture.root)
        let disk = mountedDisk(at: fixture.root, name: "Audit trash switch")
        let other = mountedDisk(at: fixture.root, name: "Audit trash elsewhere")
        model.disks = [disk, other]
        model.route = .disk(disk.identity)
        await model.scan(disk)
        model.settings.confirmsBeforeTrash = true

        let inventory = try #require(disk.inventory)
        let node = try #require(
            (1..<inventory.count).first { inventory.name(of: $0) == "doomed.bin" }
        )
        model.requestTrash([Int32(node)])
        #expect(model.pendingTrash.count == 1)

        // Somebody clicks the other disk while the question is on screen.
        model.select(.disk(other.identity))
        #expect(model.pendingTrash.isEmpty)

        // And confirming now does nothing at all — the file is still there.
        model.confirmPendingTrash()
        try await Task.sleep(for: .milliseconds(50))
        #expect(FileManager.default.fileExists(atPath: fixture.root.appending(path: "doomed.bin").path))
    }

    /// Moving something to the Trash has to take it out of the list somebody
    /// is looking at. The index is patched from the folders the items were in,
    /// and the query is run again — but only if all of that actually happens.
    @MainActor
    @Test("a file moved to the Trash leaves the list")
    func trashedFileLeavesTheList() async throws {
        var fixture = try FixtureTree(name: "model-trash-leaves")
        defer { fixture.remove() }
        try fixture.file("doomed.bin", bytes: 900_000)
        try fixture.file("keeper.bin", bytes: 900_000)

        let model = AppModel(settings: .temporary())
        model.trashDestination = ModelFixtures.trash(in: fixture.root)
        let disk = mountedDisk(at: fixture.root, name: "Audit trash leaves")
        showing(disk, in: model)
        await model.scan(disk)
        #expect(model.results.nodes.count == 2)

        let inventory = try #require(disk.inventory)
        let doomed = try #require(
            (1..<inventory.count).first { inventory.name(of: $0) == "doomed.bin" }
        )
        let items = ReviewSelection.items(for: [Int32(doomed)], in: inventory)
        await model.moveToTrash(items)

        #expect(model.lastOutcome?.moved.count == 1)
        let names = model.results.nodes.compactMap { node -> String? in
            guard let current = disk.inventory, Int(node) < current.count else { return nil }
            return current.name(of: Int(node))
        }
        #expect(names == ["keeper.bin"], "still listed: \(names)")
    }

    /// The same thing while the list is a search rather than a browse, which
    /// is the other half of the file screen and a different query path.
    @MainActor
    @Test("a file moved to the Trash leaves a filtered list too")
    func trashedFileLeavesAFilteredList() async throws {
        var fixture = try FixtureTree(name: "model-trash-filtered")
        defer { fixture.remove() }
        try fixture.file("doomed.bin", bytes: 4_000_000)
        try fixture.file("keeper.bin", bytes: 4_000_000)

        let model = AppModel(settings: .temporary())
        model.trashDestination = ModelFixtures.trash(in: fixture.root)
        let disk = mountedDisk(at: fixture.root, name: "Audit trash filtered")
        showing(disk, in: model)
        await model.scan(disk)

        model.query.minimumBytes = 1_000_000
        model.runQuery()
        #expect(model.results.nodes.count == 2)

        let inventory = try #require(disk.inventory)
        let doomed = try #require(
            (1..<inventory.count).first { inventory.name(of: $0) == "doomed.bin" }
        )
        await model.moveToTrash(ReviewSelection.items(for: [Int32(doomed)], in: inventory))

        let names = model.results.nodes.compactMap { node -> String? in
            guard let current = disk.inventory, Int(node) < current.count else { return nil }
            return current.name(of: Int(node))
        }
        #expect(names == ["keeper.bin"], "still listed: \(names)")
    }

    /// And from the Duplicates screen, whose report is a list of node numbers
    /// taken before anything moved.
    @MainActor
    @Test("a trashed file leaves the duplicates report")
    func trashedFileLeavesTheDuplicatesReport() async throws {
        var fixture = try FixtureTree(name: "model-trash-duplicates")
        defer { fixture.remove() }
        try fixture.file("one/same.bin", bytes: 2_000_000)
        try fixture.file("two/same.bin", bytes: 2_000_000)

        let model = AppModel(settings: .temporary())
        model.trashDestination = ModelFixtures.trash(in: fixture.root)
        let disk = mountedDisk(at: fixture.root, name: "Audit trash duplicates")
        showing(disk, in: model)
        await model.scan(disk)
        await model.findDuplicates(on: disk)

        let report = try #require(disk.duplicates)
        #expect(report.groups.count == 1)
        let inventory = try #require(disk.inventory)
        let doomed = try #require(report.groups.first?.nodes.first)

        await model.moveToTrash(ReviewSelection.items(for: [doomed], in: inventory))
        #expect(model.lastOutcome?.moved.count == 1)

        // Either the report is gone, or it is marked out of date. What it must
        // not do is go on offering a file that is in the Trash.
        let stale = model.duplicatesAreStale(on: disk)
        let stillOffered = disk.duplicates?.groups.contains { $0.nodes.contains(doomed) } ?? false
        #expect(stale || !stillOffered, "the report still offers a trashed file as current")
    }
}

@MainActor
@Suite("Something that just left the disk", .serialized)
struct StaleAfterTrashTests {

    init() { ModelFixtures.useScratchHome() }

    private func showing(_ fixture: FixtureTree) async -> (AppModel, Disk) {
        let model = AppModel(settings: .temporary())
        let disk = ModelFixtures.mountedDisk(at: fixture.root, name: "Stale")
        model.adopt([disk])
        await model.scan(disk)
        model.select(.disk(disk.identity))
        return (model, disk)
    }

    private func names(_ model: AppModel, _ disk: Disk) -> [String] {
        guard let inventory = disk.inventory else { return [] }
        return model.results.nodes.map { inventory.name(of: Int($0)) }
    }

    @Test("leaves the list when nothing else is running")
    func leavesTheList() async throws {
        var fixture = try FixtureTree(name: "stale-quiet")
        defer { fixture.remove() }
        let doomed = try fixture.file("huge.bin", bytes: 9_000_000)
        try fixture.file("keep.bin", bytes: 4_000_000)
        let (model, disk) = await showing(fixture)
        #expect(names(model, disk).sorted() == ["huge.bin", "keep.bin"])

        try FileManager.default.removeItem(at: doomed)
        var outcome = TrashOutcome()
        outcome.moved = [doomed.path(percentEncoded: false)]
        await model.absorb(outcome, for: disk)

        #expect(names(model, disk) == ["keep.bin"])
    }

    /// The one somebody actually hits. A scan of a big disk runs for minutes,
    /// and every change that arrives while it does is queued rather than
    /// applied — including the file the person just moved to the Trash
    /// themselves, which then sits in the list as though nothing happened.
    @Test("and leaves it while a scan is running too")
    func leavesTheListDuringAScan() async throws {
        var fixture = try FixtureTree(name: "stale-scanning")
        defer { fixture.remove() }
        let doomed = try fixture.file("huge.bin", bytes: 9_000_000)
        try fixture.file("keep.bin", bytes: 4_000_000)
        let (model, disk) = await showing(fixture)

        // A scan in flight, holding the disk exactly as a real one would.
        disk.scanToken = ScanToken()
        disk.phase = .reading(entries: 1_000, directory: "somewhere")
        defer { disk.phase = nil; disk.scanToken = nil }

        try FileManager.default.removeItem(at: doomed)
        var outcome = TrashOutcome()
        outcome.moved = [doomed.path(percentEncoded: false)]
        await model.absorb(outcome, for: disk)

        #expect(names(model, disk) == ["keep.bin"], "it is in the Trash and still on screen")
    }
}

@MainActor
@Suite("An app's leftovers", .serialized)
struct LeftoverReviewTests {

    init() { ModelFixtures.useScratchHome() }

    /// They arrive as paths rather than node numbers, and they must go through
    /// the same review list — and the same identity re-check before anything
    /// moves — as everything chosen from the file list.
    @Test("go into the same review list as everything else")
    func leftoversJoinTheReviewList() throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "diskbop-leftovers-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Caches.bin")
        try Data(repeating: 3, count: 40_960).write(to: file)

        let model = AppModel(settings: .temporary())
        let items = LeftoverScan.items([
            AppLeftovers.Item(
                path: file.path(percentEncoded: false),
                kind: .caches,
                allocated: 40_960,
                isDirectory: false
            ),
        ])
        model.review.add(items)

        #expect(model.review.count == 1)
        #expect(model.review.totalAllocated == 40_960)
        // No node number, because they have none — one borrowed from the index
        // would belong to something else.
        #expect(model.review.chosen.first?.node == -1)
        // And the file is still there: choosing is not moving.
        #expect(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
    }

    /// The overlap rule the rest of the selection follows applies here too, or
    /// a container and something inside it are both moved and the bytes are
    /// counted twice.
    @Test("something already inside a chosen folder is not added again")
    func overlapsAreRemoved() throws {
        let model = AppModel(settings: .temporary())
        var fixture = try FixtureTree(name: "overlap")
        defer { fixture.remove() }
        let folder = try fixture.directory("Containers/com.example.Thing")
        let file = try fixture.file("Containers/com.example.Thing/Data/blob.bin", bytes: 40_000)
        let container = AppLeftovers.Item(
            path: folder.path,
            kind: .container,
            allocated: 90_000,
            isDirectory: true
        )
        let inside = AppLeftovers.Item(
            path: file.path,
            kind: .container,
            allocated: 40_000,
            isDirectory: false
        )
        model.review.add(LeftoverScan.items([container, inside]))

        #expect(model.review.count == 1)
        #expect(model.review.chosen.first?.path == container.path)
    }
}
