//
//  OffloadVolumeTests.swift
//  DiskBopKitTests
//
//  An opt-in copy between two private, disposable APFS images.
//
//      DISKBOP_VOLUME_TESTS=1 swift test --filter OffloadVolumeTests
//
//  Opt-in because it attaches and detaches disk images, which is not
//  something a plain `swift test` should do on somebody's machine.
//

import Foundation
import Testing
@testable import DiskBopCore
@testable import DiskBopKit

@Suite("Offload across volumes")
struct OffloadVolumeTests {

    static let isEnabled = ProcessInfo.processInfo.environment["DISKBOP_VOLUME_TESTS"] != nil

    /// Never select, format or erase a device. Each test creates a new
    /// image file and mounts it only at its own temporary directory.
    private struct TestImage {
        let root: URL
        let volume: URL

        init(readOnly: Bool = false) throws {
            let suffix = UUID().uuidString
            root = FileManager.default.temporaryDirectory.appending(path: "diskbop-\(suffix)")
            volume = root.appending(path: "mounted", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            let image = root.appending(path: "volume.dmg")
            try Self.run([
                "create", "-size", "128m", "-fs", "APFS", "-volname", "DiskBop-\(suffix.prefix(8))",
                image.path
            ])
            let mode = readOnly ? ["-readonly"] : []
            try Self.run(["attach", "-nobrowse"] + mode + ["-mountpoint", volume.path, image.path])
        }

        @MainActor
        func disk() throws -> Disk {
            let values = try volume.resourceValues(forKeys: [.volumeUUIDStringKey])
            let uuid = try #require(values.volumeUUIDString)
            let disk = ModelFixtures.mountedDisk(at: volume, name: uuid)
            disk.isWatching = false
            let index = try Scan.run(root: volume).get().inventory
            disk.inventory = index
            disk.childIndex = ChildIndex(index)
            return disk
        }

        // A successful workspace eject can leave the file-backed device
        // attached with no mounted volume. Resolve it by the unique fixture
        // path and never rely on a device name saved before the eject.
        private func attachedDevice() throws -> String? {
            let data = try Self.run(["info", "-plist"])
            let raw = try PropertyListSerialization.propertyList(from: data, format: nil)
            let images = try #require((raw as? [String: Any])?["images"] as? [[String: Any]])
            let owned = root.appending(path: "volume.dmg").resolvingSymlinksInPath().path
            for image in images {
                guard let path = image["image-path"] as? String,
                      URL(filePath: path).resolvingSymlinksInPath().path == owned else { continue }
                let entities = try #require(image["system-entities"] as? [[String: Any]])
                let mounts = entities.compactMap { $0["mount-point"] as? String }
                for mount in mounts {
                    try #require(URL(filePath: mount).resolvingSymlinksInPath().path
                        == volume.resolvingSymlinksInPath().path)
                }
                let base = entities.first { $0["content-hint"] as? String == "GUID_partition_scheme" }
                let device = try #require(base?["dev-entry"] as? String)
                try #require(device.hasPrefix("/dev/disk") && device.count > 9)
                let numeric = device.dropFirst(9).allSatisfy(\.isNumber)
                try #require(numeric)
                return device
            }
            return nil
        }

        // macOS can briefly keep a new copy open. Recheck ownership on
        // every attempt because device numbers can be reused after eject.
        private func detachWhenIdle() throws {
            let retries = 4
            for attempt in 0...retries {
                guard let device = try attachedDevice() else { return }
                do {
                    try Self.run(["detach", device])
                    return
                } catch let error as NSError where error.domain == "DiskBopTests"
                    && error.code == Int(EBUSY) && attempt < retries {
                    Thread.sleep(forTimeInterval: 0.25 * Double(attempt + 1))
                }
            }
        }

        func detach() {
            do {
                try detachWhenIdle()
                try #require(try attachedDevice() == nil)
                // Never recursively delete a path that held a mounted drive.
                if FileManager.default.fileExists(atPath: volume.path) {
                    try #require(rmdir(volume.path) == 0)
                }
                try FileManager.default.removeItem(at: root.appending(path: "volume.dmg"))
                try #require(rmdir(root.path) == 0)
            } catch {
                Issue.record("Could not unmount the test image in \(root.path) · \(error)")
            }
        }

        @discardableResult
        static func run(_ arguments: [String]) throws -> Data {
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/hdiutil")
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            if !arguments.contains("-plist") { process.standardError = pipe }
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                let message = String(data: data, encoding: .utf8) ?? "Disk image operation failed"
                throw NSError(
                    domain: "DiskBopTests",
                    code: Int(process.terminationStatus),
                    userInfo: [NSLocalizedDescriptionKey: message]
                )
            }
            return data
        }
    }

    @MainActor
    @Test("Eject a temporary APFS volume through macOS", .enabled(if: isEnabled))
    func ejectTemporaryVolume() async throws {
        ModelFixtures.useScratchHome()
        let image = try TestImage()
        defer { image.detach() }
        let current = try #require(VolumeCatalog.ejectionTarget(at: image.volume))
        let metadata = try image.volume.resourceValues(forKeys: [.volumeUUIDStringKey])
        let actual = try #require(metadata.volumeUUIDString)
        try #require(current.identity == VolumeIdentity(uuid: actual))
        try #require(current.url?.standardizedFileURL.path == image.volume.standardizedFileURL.path)
        try #require(current.canEject)
        #expect(current.isDiskImage)
        #expect(!current.isTemporaryImage)
        let model = AppModel(settings: .temporary())
        let disk = Disk(volume: current)
        model.adopt([disk])
        defer { model.stop() }
        let folder = image.volume.appending(path: "folder", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        #expect(VolumeCatalog.ejectionTarget(at: folder) == nil)
        disk.accessURL = folder
        disk.isWatching = true
        model.startWatching(disk)
        await model.eject(disk)
        #expect(disk.ejectIssue == nil)
        #expect(!disk.volume.isMounted)
        #expect(disk.watcher == nil)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @MainActor
    @Test("Read-only disk images are temporary and vanish on Eject", .enabled(if: isEnabled))
    func installerImage() async throws {
        ModelFixtures.useScratchHome()
        let image = try TestImage(readOnly: true)
        defer { image.detach() }
        let current = try #require(VolumeCatalog.ejectionTarget(at: image.volume))
        try #require(current.isTemporaryImage && current.canEject)
        let model = AppModel(settings: .temporary())
        defer { model.stop() }
        let disk = Disk(volume: current)
        ModelFixtures.showing(disk, in: model)
        model.setWatching(true, for: disk)
        #expect(!disk.isWatching)
        try #require(model.authorize(image.volume, for: disk))
        await model.scan(disk)
        #expect(disk.inventory != nil)
        model.saveIndexesNow()
        #expect(disk.bookmark == nil)
        #expect(model.loadRecords()[disk.identity] == nil)
        #expect(disk.indexSavedAt == nil && disk.lastSnapshotDay == nil)
        await model.eject(disk)
        #expect(model.route == .disks)
        #expect(model.disks.isEmpty && model.drawerDisks.isEmpty)
        #expect(model.loadRecords()[disk.identity] == nil)
    }

    @MainActor
    @Test("The app checks both disks, moves only successes, updates both indexes", .enabled(if: isEnabled))
    func appTransfer() async throws {
        ModelFixtures.useScratchHome()
        let source = try TestImage()
        defer { source.detach() }
        let destination = try TestImage()
        defer { destination.detach() }
        let name = "Movies/2019/trip.mov"
        for root in [source.volume, destination.volume] {
            let folder = root.appending(path: name).deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let file = source.volume.appending(path: name)
        let other = source.volume.appending(path: "second.mov")
        let bytes = Data(repeating: 72, count: 8_201)
        try bytes.write(to: file)
        try Data(count: 2_000).write(to: other)
        try Data(count: 2).write(to: destination.volume.appending(path: name))
        let model = AppModel(settings: .temporary())
        model.settings.keepsHistory = false
        let first = try source.disk()
        let second = try destination.disk()
        model.adopt([first, second])
        model.select(.disk(first.identity))
        defer { model.stop() }
        let original = try #require(first.inventory)
        let map = try #require(first.childIndex)
        for url in [file, other] {
            let node = try #require(map.node(for: url.path, in: original))
            model.review.toggle(node: node, in: original)
        }
        let destinationTrash = ModelFixtures.trash(in: source.volume)
        model.trashDestination = { url in
            if url.lastPathComponent == other.lastPathComponent { throw CocoaError(.fileWriteNoPermission) }
            try destinationTrash(url)
        }
        let prepared = Offload.prepared(model.review.chosen, root: original.rootPath)
        await model.runOffload(prepared, from: first, to: second, at: destination.volume, grant: nil)
        let outcome = try #require(model.offloadOutcome)
        #expect(outcome.moved == 1 && outcome.failures.count == 1)
        #expect(outcome.namesChanged == ["trip (2).mov"])
        #expect(model.review.chosen.map(\.name) == ["second.mov"])
        #expect(model.offloadRun == nil && model.offloadToken == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(FileManager.default.fileExists(atPath: other.path))
        let saved = destination.volume.appending(path: "Movies/2019/trip (2).mov")
        #expect(try Data(contentsOf: saved) == bytes)
        #expect(try Data(contentsOf: destination.volume.appending(path: name)).count == 2)
        let updated = try #require(first.inventory)
        let received = try #require(second.inventory)
        #expect(first.childIndex?.node(for: file.path, in: updated) == nil)
        #expect(second.childIndex?.node(for: saved.path, in: received) != nil)
        let retained = destination.volume.appending(path: "second.mov")
        #expect(second.childIndex?.node(for: retained.path, in: received) != nil)
        let rescan = try Scan.run(root: destination.volume).get().inventory
        #expect(received.totalAllocated == rescan.totalAllocated)
    }

    @Test("Check a copy between two APFS volumes before moving the original", .enabled(if: isEnabled))
    func acrossVolumes() throws {
        let source = try TestImage()
        defer { source.detach() }
        let destination = try TestImage()
        defer { destination.detach() }

        let file = source.volume.appending(path: "Movies/clip.mov")
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        var data = Data(count: 6_000_000)
        for index in stride(from: 0, to: data.count, by: 512) { data[index] = UInt8(index % 251) }
        try data.write(to: file)

        var status = stat()
        #expect(lstat(file.path(percentEncoded: false), &status) == 0)
        let item = Offload.Item(
            path: file.path(percentEncoded: false),
            relativePath: "Movies/clip.mov",
            bytes: Int64(status.st_size),
            fileID: UInt64(status.st_ino),
            modified: Inventory.referenceSeconds(fromUnix: Int64(status.st_mtimespec.tv_sec)),
            isDirectory: false
        )

        // The two really are different volumes, which is the whole point.
        #expect(!Offload.onSameVolume(file, destination.volume))
        try Offload.check([item], into: destination.volume)

        var trashed: [URL] = []
        let outcome = Offload.move(item, into: destination.volume, trash: { url in
            let copy = destination.volume.appending(path: "Movies/clip.mov")
            #expect((try? Data(contentsOf: copy)) == data)
            trashed.append(url)
        })

        let copied = destination.volume.appending(path: "Movies/clip.mov")
        #expect(outcome == .moved(to: copied.path(percentEncoded: false)))
        #expect(trashed == [file])
        #expect(try Offload.digest(of: copied) == Offload.digest(of: file))
        #expect(try Data(contentsOf: copied) == data)
        #expect(try Data(contentsOf: file) == data)
    }
}
