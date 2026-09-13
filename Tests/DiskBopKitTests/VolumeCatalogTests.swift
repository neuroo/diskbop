//
//  VolumeCatalogTests.swift
//  DiskBopKitTests
//
//  Runs against the real Mac this is built on. It asserts the shape of what
//  comes back, not particular disks: what is plugged in is not ours to decide.
//

import Foundation
import Testing
@testable import DiskBopCore
@testable import DiskBopKit

@Suite("Volume catalog")
struct VolumeCatalogTests {

    @Test("the boot disk is found, and described")
    func findsTheBootDisk() throws {
        let volumes = VolumeCatalog.mountedVolumes()
        #expect(!volumes.isEmpty)

        let root = try #require(volumes.first { $0.isRoot })
        #expect(root.url?.path == "/")
        #expect(!root.name.isEmpty)
        #expect(root.connection == .internalDisk)
        #expect(root.subtitle == "Internal storage")
        // An internal Mac disk has been solid state for years; the point of
        // the check is that the probe reached the device at all rather than
        // falling back to "unknown".
        #expect(root.mediaKind == .solidState || root.mediaKind == .rotational)
    }

    @Test("identities are stable, and distinct per disk")
    func identitiesAreStable() {
        let volumes = VolumeCatalog.mountedVolumes()
        let identities = Set(volumes.map(\.identity))
        #expect(identities.count == volumes.count, "two disks share an identity")
        for volume in volumes {
            // A UUID survives a rename and a different mount point. Anything
            // else is marked unstable rather than quietly trusted.
            #expect(volume.identity.isStable || volume.identity.rawValue.hasPrefix("weak:"))
        }
        // Asking twice gives the same answers.
        let again = VolumeCatalog.mountedVolumes()
        #expect(Set(again.map(\.identity)) == identities)
    }

    @Test("the helper volumes are left out")
    func helperVolumesAreExcluded() {
        let names = VolumeCatalog.mountedVolumes().map(\.name)
        // APFS keeps Preboot, Recovery, VM and Update volumes in every
        // container. They are not disks anyone owns, and padding the list
        // with them is the first thing a bad disk utility does.
        for helper in ["Preboot", "Recovery", "VM", "Update", "xarts", "iSCPreboot", "Hardware"] {
            #expect(!names.contains(helper), "\(helper) should not be shown as a disk")
        }
    }

    @Test("capacity comes back, and adds up")
    func capacityReads() throws {
        let root = try #require(VolumeCatalog.mountedVolumes().first { $0.isRoot })
        let url = try #require(root.url)
        let reading = try #require(CapacityReader.read(url))

        #expect(reading.total > 0)
        #expect(reading.available >= 0)
        #expect(reading.available <= reading.total)
        #expect(reading.used == reading.total - reading.available)
        #expect(reading.usedFraction >= 0 && reading.usedFraction <= 1)
        #expect(reading.metric == .available)
        #expect(abs(reading.readAt.timeIntervalSinceNow) < 5)

        // Purgeable space is reported separately or not at all. It is never
        // folded into "available", because macOS would only free it if
        // something needed the room.
        if let purgeable = reading.purgeable {
            #expect(purgeable > 0)
        }
    }

    @Test("an unmounted volume reports nothing it cannot know")
    func lockedVolumesClaimNothing() {
        // Whether this Mac has one is not ours to decide; what matters is that
        // any that turn up are described as locked and sized not at all.
        for volume in VolumeCatalog.unmountedVolumes() {
            #expect(volume.url == nil)
            #expect(volume.isEncrypted)
            #expect(!volume.isMounted)
        }
    }

    @Test("a disk remembers itself across a save and a load")
    @MainActor
    func recordsRoundTrip() throws {
        let volume = try #require(VolumeCatalog.mountedVolumes().first { $0.isRoot })
        let disk = Disk(volume: volume)
        disk.capacity = CapacityReader.read(try #require(volume.url))
        disk.isWatching = true
        disk.filesUpdatedAt = Date()

        let record = DiskRecord(disk)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let restored = try decoder.decode(DiskRecord.self, from: encoder.encode(record))

        #expect(restored.identity == record.identity)
        #expect(restored.name == record.name)
        #expect(restored.isWatching)
        #expect(restored.capacity?.total == record.capacity?.total)
        #expect(restored.capacity?.available == record.capacity?.available)
        #expect(restored.capacity?.purgeable == record.capacity?.purgeable)
        // ISO 8601 has no fractional seconds, so a reading comes back rounded
        // to the second. That is the right amount of precision for something
        // shown as "checked 2 min ago".
        let written = try #require(record.capacity?.readAt)
        let read = try #require(restored.capacity?.readAt)
        #expect(abs(read.timeIntervalSince(written)) < 1)

        // A remembered disk shows as disconnected until it is found again, and
        // keeps the reading it had with the date it was taken.
        let remembered = restored.rememberedDisk()
        #expect(remembered.state == .disconnected)
        #expect(remembered.capacity?.available == disk.capacity?.available)
        #expect(remembered.capacityPhrase.hasSuffix("available"))
    }
}
