//
//  MediaProbe.swift
//  DiskBop
//

import DiskArbitration
import Foundation
import IOKit
import DiskBopCore

/// Asks the I/O registry what a volume is actually stored on.
///
/// This decides how many directories DiskBop reads at once, and getting it
/// wrong is expensive in one direction: several readers on a spinning disk
/// turn a sequential walk into a seek storm. "External" is not the question —
/// an external SSD wants the parallel path and an internal fusion drive does
/// not — so the answer comes from the device, not from where it is plugged in.
enum MediaProbe {

    struct Device {
        let kind: MediaKind
        var isDiskImage = false
    }

    /// The medium can be the SSD hosting the DMG. Device model distinguishes
    /// the mounted image even when it reports the same medium as that SSD.
    static func device(at url: URL) -> Device {
        guard let session = DASessionCreate(kCFAllocatorDefault),
              let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL),
              let description = DADiskCopyDescription(disk) as? [String: Any] else {
            return Device(kind: .unknown)
        }
        if description[kDADiskDescriptionVolumeNetworkKey as String] as? Bool == true {
            return Device(kind: .network)
        }
        let name = description[kDADiskDescriptionMediaBSDNameKey as String] as? String
        let image = isDiskImage(description)
        return Device(kind: name.map(kind(ofDeviceNamed:)) ?? .unknown, isDiskImage: image)
    }

    static func isDiskImage(_ description: [String: Any]) -> Bool {
        guard let model = description[kDADiskDescriptionDeviceModelKey as String] as? String else {
            return false
        }
        return model.trimmingCharacters(in: .whitespacesAndNewlines) == "Disk Image"
    }

    static func kind(ofDeviceNamed bsdName: String) -> MediaKind {
        let matching = IOBSDNameMatching(kIOMainPortDefault, 0, bsdName)
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != IO_OBJECT_NULL else { return .unknown }
        defer { IOObjectRelease(service) }

        // The characteristics live on the device, which is several nodes above
        // the volume in the registry, so the search walks up the parents.
        let property = IORegistryEntrySearchCFProperty(
            service,
            kIOServicePlane,
            "Device Characteristics" as CFString,
            kCFAllocatorDefault,
            IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        )
        guard let characteristics = property as? [String: Any],
              let medium = characteristics["Medium Type"] as? String else {
            return .unknown
        }
        switch medium {
        case "Solid State": return .solidState
        case "Rotational": return .rotational
        default: return .unknown
        }
    }
}
