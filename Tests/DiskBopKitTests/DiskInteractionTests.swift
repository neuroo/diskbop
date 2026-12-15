//
//  DiskInteractionTests.swift
//  DiskBopKitTests
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore
@testable import DiskBopKit

@MainActor
@Suite("Disk access and ejection", .serialized)
struct DiskInteractionTests {
    init() { ModelFixtures.useScratchHome() }

    private func system() -> Disk {
        Disk(volume: DiscoveredVolume(
            identity: VolumeIdentity(uuid: "local-\(UUID())"),
            url: URL(filePath: "/"),
            name: "Macintosh HD",
            connection: .internalDisk,
            mediaKind: .solidState,
            format: "APFS",
            isReadOnly: true,
            isEncrypted: false,
            isRoot: true,
            ejectable: true
        ))
    }

    private func external() -> Disk {
        Disk(volume: SampleDisks.volume(name: "disk-\(UUID())", connection: .external, media: .solidState))
    }

    private func showing(_ disk: Disk) -> AppModel {
        let model = AppModel(settings: .temporary())
        model.settings.keepsHistory = false
        model.adopt([disk])
        return model
    }

    @Test("Capacity-only disks prompt at the root on explicit clicks and keep watching on Cancel")
    func firstClick() throws {
        for disk in [system(), external()] {
            disk.isWatching = true
            let model = showing(disk)
            var requests: [URL] = []
            model.accessPicker = { url, message, prompt in
                requests.append(url)
                #expect(message.contains(disk.volume.name))
                #expect(prompt == "Allow & Scan")
                return nil
            }
            model.select(.disk(disk.identity))
            #expect(requests.isEmpty)
            model.exploreDisk(disk)
            #expect(model.selectedDisk === disk)
            #expect(requests == [disk.volume.url].compactMap(\.self))
            #expect(disk.accessURL == nil && disk.bookmark == nil && disk.inventory == nil)
            #expect(disk.isWatching && disk.watcher == nil && disk.state == .capacityOnly)
        }
    }

    @Test("A narrower grant is kept on Cancel and changed only after explicit selection")
    func expandedAccess() async throws {
        var fixture = try FixtureTree(name: "choose-disk")
        defer { fixture.remove() }
        let folder = try fixture.directory("Narrow")
        try fixture.file("Narrow/image", bytes: 42_000)
        try fixture.file("Shared/elsewhere", bytes: 32_000)
        let disk = system()
        let model = showing(disk)
        defer { model.stop() }
        try #require(model.authorize(folder, for: disk))
        await model.scan(disk)
        let prior = try #require(disk.inventory?.revision)
        let bookmark = disk.bookmark
        let scope = disk.scopeID
        model.accessPicker = { start, _, _ in
            #expect(start.path == "/")
            return nil
        }
        model.exploreDisk(disk)
        #expect(disk.scopeID == scope && disk.bookmark == bookmark)
        #expect(disk.inventory?.revision == prior && disk.accessURL == folder)
        model.accessPicker = { start, _, _ in
            #expect(start.path == "/")
            return fixture.root
        }
        model.exploreDisk(disk)
        #expect(disk.scopeID != scope && disk.accessURL == fixture.root)
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while (disk.inventory == nil || disk.scanToken != nil) && .now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        let index = try #require(disk.inventory)
        #expect((0..<index.count).contains { index.name(of: $0) == "elsewhere" })
        #expect(model.query.scope == 0 && !disk.hasDiskAccess)
    }

    @Test("A grant to the volume itself reopens at the top without another prompt")
    func reuse() throws {
        let model = SampleDisks.model()
        let disk = try #require(model.selectedDisk)
        let inventory = try #require(disk.inventory)
        let folder = try #require((1..<inventory.count).first {
            InventoryQuery.isNavigable(Int32($0), in: inventory)
        })
        try #require(disk.hasDiskAccess)
        model.open(folder: Int32(folder))
        model.accessPicker = { _, _, _ in Issue.record("Unexpected picker"); return nil }
        model.exploreDisk(disk)
        #expect(model.query.scope == 0)
        #expect(disk.inventory?.revision == inventory.revision)
    }

    @Test("Revocation during a picker prevents applying the returned URL to a new scope")
    func revoke() throws {
        let fixture = try FixtureTree(name: "scope-revoked")
        defer { fixture.remove() }
        let disk = system()
        let model = showing(disk)
        model.accessPicker = { _, _, _ in
            disk.scopeID = UUID()
            return fixture.root
        }
        model.exploreDisk(disk)
        #expect(disk.accessURL == nil && disk.scanToken == nil)
    }

    @Test("A disk map, disconnected disk, network share and startup volume never offer Eject")
    func neverEject() async {
        let map = external()
        map.mapEnvelope = DiskMap.Envelope(
            from: "Test",
            savedAt: Date(),
            diskName: "Map",
            total: 0,
            available: 0,
            scopePath: "/",
            unreadableCount: 0
        )
        let offline = Disk(volume: ModelFixtures.volume("old", at: nil))
        let network = Disk(volume: SampleDisks.volume(name: "Share", connection: .network, media: .unknown))
        for disk in [system(), offline, network, map] {
            let model = showing(disk)
            model.accessPicker = { _, _, _ in Issue.record("Unexpected picker"); return nil }
            #expect(!disk.canEject)
            await model.eject(disk) { _ in
                Issue.record("Unexpected unmount request")
                return .failure(.changed)
            }
            if disk === map || disk === offline { model.exploreDisk(disk) }
            #expect(!disk.isEjecting)
        }
    }

    @Test("A failed eject releases the busy state and keeps the original grant")
    func ejectFailure() async throws {
        let disk = external()
        let model = showing(disk)
        let root = try #require(disk.volume.url)
        let folder = root.appending(path: "Folder")
        disk.accessURL = folder
        let token = ScanToken()
        disk.scanToken = token
        let action = Task {
            await model.eject(disk) { target in
                #expect(target.url == root)
                return .failure(.refused("In use"))
            }
        }
        while !disk.isEjecting && !token.isCancelled { await Task.yield() }
        await model.eject(disk) { _ in
            Issue.record("Duplicate eject")
            return .failure(.busy)
        }
        await action.value
        #expect(token.isCancelled && !disk.isEjecting)
        #expect(disk.volume.url == root && disk.accessURL == folder)
        #expect(disk.ejectIssue?.contains("In use") == true)
    }

    @Test("Unplugging a disk and a same-named installer keeps only the external disk")
    func keepExternal() async throws {
        let mount = URL(filePath: "/Volumes/Example")
        let name = "Portable-\(UUID())"
        let image = DiscoveredVolume(
            identity: VolumeIdentity(uuid: UUID().uuidString),
            url: mount,
            name: name,
            connection: .external,
            mediaKind: .solidState,
            format: "HFS+",
            isReadOnly: true,
            isEncrypted: false,
            isRoot: false,
            ejectable: true,
            isDiskImage: true
        )
        var drive = image
        drive.isDiskImage = false
        let actual = Disk(volume: drive)
        let model = showing(actual)
        defer { model.stop() }
        // Simulate an older DiskBop that saved the installer as an SSD.
        model.saveRecords()
        try #require(model.loadRecords()[actual.identity] != nil)
        let external = ModelFixtures.volume(name, at: mount)
        model.disks = []
        await model.applyVolumes([image, external], readCapacity: false)
        try #require(model.disks.count == 2)
        model.select(.disk(image.identity))
        model.saveRecords()
        #expect(model.loadRecords()[image.identity] == nil)
        #expect(model.loadRecords()[external.identity] != nil)
        await model.applyVolumes([], readCapacity: false)
        #expect(model.route == .disks)
        #expect(model.drawerDisks.map(\.identity) == [external.identity])
        model.disks = []
        await model.applyVolumes([], readCapacity: false)
        #expect(model.disks.map(\.identity) == [external.identity])
    }

    @Test("Ejecting a new drive in Finder before its first save still keeps the card")
    func earlyUnmount() async {
        let disk = external()
        let model = showing(disk)
        defer { model.stop() }
        let id = disk.identity
        await model.applyVolumes([], readCapacity: false)
        #expect(model.disks.contains { $0.identity == id && $0.isRememberedOnly })
        #expect(model.loadRecords()[id] != nil)
        model.disks = []
        await model.applyVolumes([], readCapacity: false)
        #expect(model.drawerDisks.contains { $0.identity == id })
    }

    @Test("An old request never detaches a replacement mount")
    func replacement() async throws {
        let disk = external()
        let model = showing(disk)
        let token = ScanToken()
        disk.scanToken = token
        let action = Task {
            await model.eject(disk) { _ in
                Issue.record("Ejected the wrong disk")
                return .failure(.changed)
            }
        }
        while !token.isCancelled { await Task.yield() }
        let mount = URL(filePath: "/Volumes/Replacement")
        disk.volume = ModelFixtures.volume("replacement", at: mount)
        await action.value
        #expect(disk.volume.url == mount && !disk.isEjecting)
    }
}
