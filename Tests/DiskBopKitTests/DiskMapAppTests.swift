//
//  DiskMapAppTests.swift
//  DiskBopKitTests
//

import Foundation
import Testing
@testable import DiskBopCore
@testable import DiskBopKit

@MainActor
@Suite("Disk maps in the app")
struct DiskMapAppTests {

    private func mapDisk() throws -> (AppModel, Disk) {
        let model = SampleDisks.model()
        let inventory = SampleDisks.inventory()
        let map = DiskMap(
            envelope: DiskMap.Envelope(
                from: "Dad's Mac",
                savedAt: Date(timeIntervalSinceNow: -40 * 86_400),
                diskName: "Dad's Macintosh HD",
                total: 256_000_000_000,
                available: 18_400_000_000,
                scopePath: inventory.rootPath,
                unreadableCount: 0
            ),
            inventory: inventory
        )
        model.adopt(map)
        let disk = try #require(model.selectedDisk)
        return (model, disk)
    }

    @Test("A map is a disk you can look through and never move anything on")
    func trashIsRefused() throws {
        let (model, disk) = try mapDisk()
        #expect(disk.isMap)
        #expect(disk.state == .map)

        let node = try #require(model.results.nodes.first)
        model.requestTrash([node])
        // Nothing is queued, so no confirmation can appear and nothing can be
        // confirmed into the Trash.
        #expect(model.pendingTrash.isEmpty)
    }

    @Test("A map is old enough to say so")
    func staleBanner() throws {
        let (_, disk) = try mapDisk()
        let banner = disk.mapAgeBanner
        #expect(banner?.hasPrefix("This map is 40 days old") == true)
    }

    @Test("A map's card says where it came from, not how fresh it is")
    func cardWording() throws {
        let (_, disk) = try mapDisk()
        #expect(disk.mapSubtitle?.hasPrefix("Disk map from Dad's Mac · saved ") == true)
        #expect(disk.mapCapacityLine?.hasSuffix("when it was saved") == true)
        // Freshness belongs to a disk that is here. A map has none.
        #expect(disk.isMap)
    }

    @Test("A map survives being written and read back whole")
    func roundTrip() throws {
        let (_, disk) = try mapDisk()
        let envelope = try #require(disk.mapEnvelope)
        let inventory = try #require(disk.inventory)
        let bytes = try DiskMap(envelope: envelope, inventory: inventory).encoded()
        let read = try DiskMap(decoding: bytes)

        #expect(read.envelope == envelope)
        #expect(read.inventory.count == inventory.count)
        #expect(read.inventory.totalAllocated == inventory.totalAllocated)
    }

    @Test("A flagged list round-trips, and a file that moved is not found")
    func listRoundTrip() throws {
        let (model, disk) = try mapDisk()
        let inventory = try #require(disk.inventory)
        let node = try #require(model.results.nodes.first)
        model.review.toggle(node: node, in: inventory)

        let text = FlaggedList.text(
            items: model.review.chosen.map { (path: $0.path, size: $0.allocated) },
            mapName: disk.volume.name,
            from: "Romain's Mac"
        )
        let entries = FlaggedList.entries(from: text)
        #expect(entries.count == 1)
        let entry = try #require(entries.first)
        #expect(entry.path == model.review.chosen[0].path)
        // Written in words, read back in bytes, close enough to call unchanged.
        #expect(!entry.hasChanged(from: model.review.chosen[0].allocated))

        // A path nobody has any more resolves to nothing.
        let missing = FlaggedList.entries(from: "/Volumes/Gone/thing.mov\t4 GiB\n")
        #expect(missing.count == 1)
        let children = ChildIndex(inventory)
        #expect(children.node(for: "/Volumes/Gone/thing.mov", in: inventory) == nil)
    }

    @Test("Discovery never drops a map, because a map is not a volume")
    func mapsSurviveRefresh() async throws {
        let (model, _) = try mapDisk()
        await model.refreshVolumes(readCapacity: false)
        #expect(model.disks.contains { $0.isMap })
    }
}

@MainActor
@Suite("The Reel's refusals")
struct MediaRefusalTests {

    @Test("Sift and Offload are not offered for a map")
    func notForAMap() throws {
        let model = SampleDisks.model()
        model.adopt(SampleDisks.map())
        let disk = try #require(model.selectedDisk)
        #expect(disk.isMap)
        #expect(!model.canSift(disk))
        #expect(!model.canOffload(from: disk))

        // And asking anyway does nothing.
        model.sift([1], on: disk)
        #expect(model.sift.nodes.isEmpty)
    }

    @Test("Nor for a disk that is not here")
    func notWhenDisconnected() throws {
        let model = SampleDisks.model(selecting: 3)
        let disk = try #require(model.selectedDisk)
        #expect(!disk.volume.isMounted)
        #expect(!model.canSift(disk))
        #expect(!model.canOffload(from: disk))
    }

    @Test("A media table is never written for an encrypted disk")
    func encryptedKeepsItInMemory() throws {
        let model = SampleDisks.model()
        let disk = try #require(model.disks.first { $0.volume.isEncrypted })
        disk.mediaTable = SampleDisks.model().selectedDisk?.mediaTable ?? MediaTable()
        #expect(!disk.mediaTable.isEmpty)

        model.saveMediaTable(for: disk)
        let file = try #require(AppSupport.mediaFile(for: disk.identity.rawValue))
        #expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))

        // And locking takes what was held in memory with it.
        model.releaseForTesting(disk)
        #expect(disk.mediaTable.isEmpty)
        #expect(disk.changeLog.isEmpty)
    }
}
