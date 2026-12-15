//
//  ModelFixtures.swift
//  DiskBopKitTests
//
//  What a test needs before it can drive an `AppModel`, in one place so the
//  suites that grew out of `AppModelTests` cannot each keep their own copy.
//

import Foundation
import DiskBopCore
@testable import DiskBopKit

enum ModelFixtures {

    /// Points the container at a scratch home, so settings and indexes never
    /// land in the real one.
    ///
    /// `AppSupport.directory()` asks Foundation where Application Support is,
    /// and Foundation asks `CFFIXED_USER_HOME` first — which is the only way
    /// to move the whole container without a second path derivation in the
    /// app. Every suite that touches an `AppModel` must call this: one that
    /// did not overwrote the real `disks.json` on the machine it ran on.
    static func useScratchHome() {
        let scratch = FileManager.default.temporaryDirectory
            .appending(path: "diskbop-model-tests", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        setenv("CFFIXED_USER_HOME", scratch.path(percentEncoded: false), 1)
    }

    /// Same filesystem move and all real identity checks. Test files never
    /// enter the user's Trash or collide with something already there.
    static func trash(in root: URL) -> TrashService.Destination {
        { file in
            let scope = root.standardizedFileURL.path
            guard file.standardizedFileURL.path.hasPrefix(scope + "/") else {
                throw CocoaError(.fileWriteNoPermission)
            }
            let folder = root.appending(path: ".fixture-trash", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: file, to: folder.appending(path: UUID().uuidString))
        }
    }

    static func volume(_ name: String, at url: URL?, encrypted: Bool = false) -> DiscoveredVolume {
        DiscoveredVolume(
            identity: VolumeIdentity(uuid: name),
            url: url,
            name: name,
            connection: .external,
            mediaKind: .solidState,
            format: "APFS",
            isReadOnly: false,
            isEncrypted: encrypted,
            isRoot: false
        )
    }

    @MainActor
    static func mountedDisk(at root: URL, name: String = "Audit") -> Disk {
        let disk = Disk(volume: volume(name, at: root))
        disk.accessURL = root
        disk.isWatching = true
        return disk
    }

    /// The Reel's set for a disk, built the way the screen builds it.
    @MainActor
    static func mediaSet(on disk: Disk, in model: AppModel) -> MediaSet {
        guard let inventory = disk.inventory else { return MediaSet(items: []) }
        return MediaSet.of(
            inventory,
            under: model.query.scope,
            children: model.childIndex(for: disk),
            table: disk.mediaTable
        )
    }

    /// Adopts the disk *and* opens it, which is the state these tests are
    /// about: the model only queries the disk that is on screen.
    @MainActor
    static func showing(_ disk: Disk, in model: AppModel) {
        model.adopt([disk])
        model.select(.disk(disk.identity))
    }
}
