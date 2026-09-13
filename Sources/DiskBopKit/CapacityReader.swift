//
//  CapacityReader.swift
//  DiskBop
//

import Foundation
import DiskBopCore

/// Reads how much space a volume has.
///
/// Never from the main thread. A capacity query needs no walk of the tree, but
/// it still goes to the filesystem, and a filesystem that is busy — or a disk
/// that is asleep — can take a while to answer. The window shows the cached
/// figure and its age until a new one arrives.
enum CapacityReader {

    private static let keys: Set<URLResourceKey> = [
        .volumeTotalCapacityKey,
        .volumeAvailableCapacityKey,
        .volumeAvailableCapacityForImportantUsageKey,
    ]

    static func read(_ url: URL) -> CapacityReading? {
        // Ask for the values now rather than accepting whatever the URL last
        // cached, which is how a "refreshed" reading ends up being the old one.
        var url = url
        url.removeAllCachedResourceValues()
        guard let values = try? url.resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity, total > 0 else {
            return nil
        }

        // Two different answers to "how much is free". The plain one is what
        // the filesystem has; the important-usage one includes content macOS
        // would purge if something needed the room. DiskBop shows the first
        // and mentions the difference, rather than quoting the larger number
        // as free space.
        let available = Int64(values.volumeAvailableCapacity ?? 0)
        let important = values.volumeAvailableCapacityForImportantUsage
        let purgeable = important.map { $0 - available }

        return CapacityReading(
            total: Int64(total),
            available: available,
            purgeable: (purgeable ?? 0) > 1_048_576 ? purgeable : nil,
            metric: .available,
            readAt: Date()
        )
    }
}
