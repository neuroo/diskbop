//
//  VolumeCatalog.swift
//  DiskBop
//

import DiskArbitration
import Foundation
import IOKit
import DiskBopCore

/// A disk as the system describes it, before DiskBop knows anything about what
/// is on it.
struct DiscoveredVolume: Sendable, Identifiable {

    enum Connection: String, Sendable {
        case internalDisk
        case external
        case network
    }

    let identity: VolumeIdentity
    /// `nil` when the volume exists but is not mounted, which is what a locked
    /// encrypted disk looks like.
    let url: URL?
    let name: String
    let connection: Connection
    let mediaKind: MediaKind
    let format: String
    let isReadOnly: Bool
    let isEncrypted: Bool
    let isRoot: Bool
    var ejectable = false
    var isDiskImage = false

    /// A mounted installer should have an Eject button, but no offline card,
    /// saved index or low-space warnings. Writable images can hold user data.
    var isTemporaryImage: Bool {
        isDiskImage && isReadOnly && !isRoot && connection != .network
    }

    var canEject: Bool {
        guard let url, url.isFileURL, !isRoot, connection == .external, ejectable else { return false }
        return url.standardizedFileURL.path != "/"
    }

    var id: VolumeIdentity { identity }
    var isMounted: Bool { url != nil }

    /// What the card says under the name: "External SSD", "Internal storage".
    var subtitle: String {
        if isDiskImage { return isTemporaryImage ? "Read-only disk image" : "Disk image" }
        return switch (connection, mediaKind) {
        case (.internalDisk, _): "Internal storage"
        case (.network, _): "Network volume"
        case (.external, .solidState): "External SSD"
        case (.external, .rotational): "External hard disk"
        case (.external, _): isEncrypted ? "Encrypted disk" : "External disk"
        }
    }
}

/// Finds the disks worth showing.
///
/// Two things are deliberately not done here. APFS helper volumes — Preboot,
/// Recovery, VM — are not disks anyone owns, so they are left out rather than
/// padding the list. And the free space of volumes sharing an APFS container
/// is never added up: they share it, so a total would count the same bytes
/// once per volume.
enum VolumeCatalog {

    private static let keys: Set<URLResourceKey> = [
        .volumeNameKey, .volumeLocalizedNameKey, .volumeUUIDStringKey, .volumeCreationDateKey,
        .volumeIsInternalKey, .volumeIsBrowsableKey, .volumeIsReadOnlyKey, .volumeIsRootFileSystemKey,
        .volumeIsEjectableKey, .volumeIsRemovableKey, .volumeLocalizedFormatDescriptionKey,
        .volumeTotalCapacityKey, .volumeIsEncryptedKey,
    ]

    /// Off the main thread: mounting a stale network volume can block for a
    /// long time inside these calls.
    static func mountedVolumes() -> [DiscoveredVolume] {
        let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: Array(keys), options: [.skipHiddenVolumes]
        ) ?? []
        return urls.compactMap(volume(at:))
    }

    private static func volume(at url: URL) -> DiscoveredVolume? {
        guard let values = try? url.resourceValues(forKeys: keys),
              values.volumeIsBrowsable == true,
              let total = values.volumeTotalCapacity, total > 0 else {
            return nil
        }
        return describe(url, values: values)
    }

    /// Re-read the mount itself at the moment of ejection. A previously
    /// selected folder can outlive its volume or point at a new disk.
    static func ejectionTarget(at url: URL) -> DiscoveredVolume? {
        let fresh = URL(filePath: url.path, directoryHint: .isDirectory)
        guard let values = try? fresh.resourceValues(forKeys: keys.union([.volumeURLKey, .volumeIsLocalKey])),
              let root = values.volume, values.volumeIsLocal == true,
              root.standardizedFileURL.path == fresh.standardizedFileURL.path else { return nil }
        return describe(fresh, values: values)
    }

    private static func describe(_ url: URL, values: URLResourceValues) -> DiscoveredVolume {
        let name = values.volumeLocalizedName ?? values.volumeName ?? url.lastPathComponent
        let identity = values.volumeUUIDString.map(VolumeIdentity.init(uuid:))
            ?? VolumeIdentity(name: name, created: values.volumeCreationDate)

        let device = MediaProbe.device(at: url)
        let mediaKind = device.kind
        let connection: DiscoveredVolume.Connection
        if mediaKind == .network {
            connection = .network
        } else {
            connection = values.volumeIsInternal == true ? .internalDisk : .external
        }

        return DiscoveredVolume(
            identity: identity,
            url: url,
            name: name,
            connection: connection,
            mediaKind: mediaKind,
            format: values.volumeLocalizedFormatDescription ?? "Unknown format",
            isReadOnly: values.volumeIsReadOnly ?? false,
            isEncrypted: values.volumeIsEncrypted == true,
            isRoot: values.volumeIsRootFileSystem ?? false,
            ejectable: values.volumeIsEjectable == true || values.volumeIsRemovable == true,
            isDiskImage: device.isDiskImage
        )
    }

    /// Volumes that exist on a connected disk but are not mounted — which is
    /// what an encrypted disk waiting for its password looks like.
    ///
    /// DiskBop shows these and stops there. It reports no size for them and
    /// never asks for a password: unlocking is macOS's job, and a utility that
    /// collects disk passwords in a window of its own is a utility nobody
    /// should install.
    static func unmountedVolumes() -> [DiscoveredVolume] {
        guard let session = DASessionCreate(kCFAllocatorDefault) else { return [] }
        guard let matching = IOServiceMatching("IOMedia") as NSMutableDictionary? else { return [] }
        matching["Leaf"] = true
        matching["Whole"] = false

        var iterator: io_iterator_t = IO_OBJECT_NULL
        guard IOServiceGetMatchingServices(
            kIOMainPortDefault, matching as CFDictionary, &iterator
        ) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }

        var found: [DiscoveredVolume] = []
        while case let media = IOIteratorNext(iterator), media != IO_OBJECT_NULL {
            defer { IOObjectRelease(media) }
            guard let volume = unmountedVolume(media: media, session: session) else { continue }
            found.append(volume)
        }
        return found
    }

    /// Disk Arbitration hands the UUID back as a `CFUUID`, which does not
    /// bridge to a Swift type, so it is read as a Core Foundation value or not
    /// at all.
    private static func volumeUUID(in description: [String: Any]) -> String? {
        guard let value = description[kDADiskDescriptionVolumeUUIDKey as String] else { return nil }
        let raw = value as CFTypeRef
        guard CFGetTypeID(raw) == CFUUIDGetTypeID() else { return nil }
        return CFUUIDCreateString(kCFAllocatorDefault, unsafeDowncast(raw, to: CFUUID.self)) as String?
    }

    private static func unmountedVolume(media: io_service_t, session: DASession) -> DiscoveredVolume? {
        guard let disk = DADiskCreateFromIOMedia(kCFAllocatorDefault, session, media),
              let description = DADiskCopyDescription(disk) as? [String: Any] else {
            return nil
        }
        // A mounted volume is already in the other list.
        guard description[kDADiskDescriptionVolumePathKey as String] == nil else { return nil }
        // Filesystem-less partitions — EFI, containers, Apple_Boot — are
        // hardware, not disks a person keeps things on.
        guard let kind = description[kDADiskDescriptionVolumeKindKey as String] as? String,
              kind == "apfs" || kind == "hfs" || kind == "exfat" || kind == "msdos" else {
            return nil
        }
        let encrypted = description[kDADiskDescriptionMediaEncryptedKey as String] as? Bool ?? false
        let name = description[kDADiskDescriptionVolumeNameKey as String] as? String
            ?? description[kDADiskDescriptionMediaNameKey as String] as? String
            ?? "Untitled"
        let uuid = volumeUUID(in: description)

        // An unmounted volume that is not encrypted is usually one someone
        // ejected on purpose, so only the locked ones are worth a card.
        guard encrypted, !MediaProbe.isDiskImage(description) else { return nil }

        let bsdName = description[kDADiskDescriptionMediaBSDNameKey as String] as? String
        return DiscoveredVolume(
            identity: uuid.map(VolumeIdentity.init(uuid:)) ?? VolumeIdentity(name: name, created: nil),
            url: nil,
            name: name,
            connection: description[kDADiskDescriptionDeviceInternalKey as String] as? Bool == true
                ? .internalDisk : .external,
            mediaKind: bsdName.map(MediaProbe.kind(ofDeviceNamed:)) ?? .unknown,
            format: kind.uppercased(),
            isReadOnly: false,
            isEncrypted: true,
            isRoot: false
        )
    }
}
