//
//  MapIsReadOnlyTests.swift
//  DiskBopKitTests
//
//  A disk map is a list of somebody else's files, sent so they can be looked
//  through on another Mac. Nothing on it exists here, so nothing that touches
//  a real file may run against one — and the guard belongs next to the thing
//  being guarded, not only in the view that happens to offer it today.
//

import Testing
@testable import DiskBopCore
@testable import DiskBopKit

@MainActor
@Suite("A map is read-only")
struct MapIsReadOnlyTests {

    private func mapDisk(_ model: AppModel) throws -> Disk {
        model.adopt(SampleDisks.map())
        let disk = try #require(model.disks.first { $0.isMap })
        #expect(disk.inventory != nil, "the sample drawer needs a map with files in it")
        return disk
    }

    @Test("nothing on a map can be asked to move")
    func trashRefusesAMap() throws {
        let model = SampleDisks.model()
        let disk = try mapDisk(model)
        model.select(.disk(disk.identity))
        let inventory = try #require(disk.inventory)
        let file = try #require((1..<inventory.count).first { !inventory.isDirectory($0) })

        model.settings.confirmsBeforeTrash = true
        model.requestTrash([Int32(file)])
        #expect(model.pendingTrash.isEmpty)
    }

    @Test("nothing on a map can be read, previewed or sifted")
    func readingRefusesAMap() async throws {
        let model = SampleDisks.model()
        let disk = try mapDisk(model)
        let inventory = try #require(disk.inventory)
        let children = ChildIndex(inventory)

        // Reading dates opens files, which is one of three things this app
        // ever does to a file's contents — and a map's paths came off another
        // Mac. `/Users/…/Documents/x.pdf` resolves here too, to somebody
        // else's file, so this is not merely pointless.
        let set = MediaSet.of(inventory, children: children, table: disk.mediaTable)
        let outcome = await model.readDates(
            for: disk, items: set.items, generation: set.generation
        ) { _ in }
        #expect(outcome.reads.isEmpty)
        #expect(outcome.failed == 0)

        // Duplicates reads them in full.
        #expect(!model.canFindDuplicates(on: disk))

        // And Sift shows previews of them.
        model.sift([Int32(1)], on: disk)
        #expect(model.sift.nodes.isEmpty)
        #expect(!model.canSift(disk))
    }

    @Test("nothing can be copied off a map, or onto one")
    func offloadRefusesAMap() async throws {
        let model = SampleDisks.model()
        let map = try mapDisk(model)
        let real = try #require(model.disks.first { !$0.isMap && $0.volume.isMounted })

        let somewhere = try #require(real.volume.url ?? map.volume.url)

        await model.runOffload([], from: map, to: real, at: somewhere, grant: nil)
        #expect(model.offloadRun == nil)
        #expect(model.offloadOutcome == nil)

        await model.runOffload([], from: real, to: map, at: somewhere, grant: nil)
        #expect(model.offloadRun == nil)
        #expect(model.offloadOutcome == nil)
    }
}
