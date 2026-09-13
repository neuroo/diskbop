//
//  Freshness.swift
//  DiskBopCore
//

import Foundation

/// How old a reading is, said the way a person would.
///
/// Two of these are shown for every disk and they are deliberately separate:
/// how much space is free is a question the system answers in microseconds,
/// and what is on the disk is a question that takes a walk of the tree. A
/// single "last updated" would have to be the older of the two, which would
/// make a fresh capacity reading look stale.
public enum Freshness: Sendable, Equatable {
    case never
    case moments
    case minutes(Int)
    case hours(Int)
    case days(Int)

    public init(since date: Date, now: Date = Date()) {
        let seconds = max(0, now.timeIntervalSince(date))
        switch seconds {
        case ..<45: self = .moments
        case ..<3600: self = .minutes(max(1, Int(seconds / 60)))
        case ..<86400: self = .hours(max(1, Int(seconds / 3600)))
        default: self = .days(max(1, Int(seconds / 86400)))
        }
    }

    public var phrase: String {
        switch self {
        case .never: "not yet"
        case .moments: "just now"
        case .minutes(let count): "\(count) min ago"
        case .hours(let count): count == 1 ? "an hour ago" : "\(count) hours ago"
        case .days(let count): count == 1 ? "yesterday" : "\(count) days ago"
        }
    }
}

/// Bytes in the units the filesystem actually works in.
///
/// **KiB, MiB, GiB** — powers of 1024, spelled so. Finder and the disk's box
/// both use powers of 1000, which is why a "2 TB" drive formats to 1.82 TiB,
/// and DiskBop deliberately does not follow them: every number in this app
/// comes from a block count, and reporting block counts in decimal units means
/// the figures on screen never quite add up against the ones underneath. The
/// unit is written out on every value so there is nothing to guess about.
public enum ByteText {

    private static let units = ["bytes", "KiB", "MiB", "GiB", "TiB", "PiB"]

    /// 512 KiB, 8.2 GiB, 684 GiB.
    ///
    /// One decimal below a hundred and none above it: "8.2 GiB" is a size
    /// someone can hold in their head, and "683.6 GiB" is a measurement.
    public static func short(_ bytes: Int64) -> String {
        guard bytes >= 1024 else { return "\(bytes.formatted()) bytes" }
        var value = Double(bytes)
        var unit = 0
        while value >= 1024, unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        let digits = value < 100 ? 1 : 0
        return "\(value.formatted(.number.precision(.fractionLength(digits)))) \(units[unit])"
    }

    /// For a figure that is a floor rather than an answer.
    public static func atLeast(_ bytes: Int64) -> String { "at least \(short(bytes))" }
}

/// "1 item", "4,120 items". Said in enough places to be worth one answer.
public enum Count {
    public static func items(_ count: Int) -> String {
        count == 1 ? "1 item" : "\(count.formatted()) items"
    }

    public static func of(_ count: Int, _ singular: String, _ plural: String) -> String {
        count == 1 ? "1 \(singular)" : "\(count.formatted()) \(plural)"
    }
}
