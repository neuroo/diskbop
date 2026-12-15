//
//  VolumeIdentity.swift
//  DiskBopCore
//

import Foundation

/// How DiskBop remembers a disk between launches.
///
/// Not the name and not the mount path: both change. Two external disks called
/// "Backup" are two disks, and the same disk is `/Volumes/Backup` today and
/// `/Volumes/Backup 1` tomorrow if something else got there first. The volume's
/// own UUID survives both, a rename, and being plugged into another Mac.
public struct VolumeIdentity: Hashable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// The volume's UUID where the filesystem has one. Where it does not —
    /// some exFAT and network volumes — a name and creation date together are
    /// the best available, and are marked as such so nothing treats them as a
    /// guarantee.
    public init(uuid: String) {
        self.rawValue = "uuid:\(uuid)"
    }

    public init(name: String, created: Date?) {
        let stamp = created.map { String(Int($0.timeIntervalSinceReferenceDate)) } ?? "unknown"
        self.rawValue = "weak:\(name):\(stamp)"
    }

    /// True when the identity is a UUID and will survive a rename or a
    /// different mount point.
    public var isStable: Bool { rawValue.hasPrefix("uuid:") }

    public var description: String { rawValue }
}

/// A capacity reading, with what was measured and when.
///
/// macOS answers "how much is available" in more than one way, and the answers
/// differ by tens of gigabytes on a Mac with purgeable content. Which one this
/// is travels with the number so nothing can quietly substitute another.
public struct CapacityReading: Sendable, Equatable, Codable {

    public enum Metric: String, Sendable, Codable {
        /// `volumeAvailableCapacityKey`: free space as the filesystem has it.
        case available
        /// `volumeAvailableCapacityForImportantUsageKey`: what the system would
        /// free up if asked, purgeable content included. Larger, and not the
        /// same claim.
        case importantUsage
    }

    public let total: Int64
    public let available: Int64
    /// Extra space the system says it could reclaim, where it is known and
    /// larger than `available`. Shown as its own figure, never folded in.
    public let purgeable: Int64?
    public let metric: Metric
    public let readAt: Date

    public init(total: Int64, available: Int64, purgeable: Int64?, metric: Metric, readAt: Date) {
        self.total = total
        self.available = available
        self.purgeable = purgeable
        self.metric = metric
        self.readAt = readAt
    }

    public var used: Int64 { max(0, total - available) }

    /// Between 0 and 1, for the bar. Zero when the total is unknown rather
    /// than a full bar, because an unknown disk is not a full one.
    public var usedFraction: Double {
        total > 0 ? min(1, max(0, Double(used) / Double(total))) : 0
    }

    public var isLow: Bool { total > 0 && available >= 0 && Double(available) / Double(total) < 0.1 }
}
