//
//  SnapshotRetention.swift
//  DiskBopCore
//

import Foundation

/// Which days of history are worth keeping.
///
/// Seven daily, the last of each of four weeks, the last of each of twelve
/// months, every pinned day, and a hard cap in bytes after which the oldest
/// monthlies go first. Pure arithmetic over dates so it can be tested without
/// writing a file: the storage layer asks what to keep and deletes the rest.
///
/// A day's snapshot is a few megabytes — measured at 9.3 MB for three million
/// entries — so full retention is around 100 MB for one busy disk. That is
/// real, which is why the cap exists and why Storage settings shows the figure
/// rather than an estimate.
public enum SnapshotRetention {

    public static let dailies = 7
    public static let weeklies = 4
    public static let monthlies = 12
    public static let maximumBytes: Int64 = 250 << 20

    public struct Candidate: Sendable, Equatable {
        public let day: Date
        public let bytes: Int64
        public let isPinned: Bool

        public init(day: Date, bytes: Int64, isPinned: Bool = false) {
            self.day = day
            self.bytes = bytes
            self.isPinned = isPinned
        }
    }

    /// The days to keep, newest first. Everything else is deleted.
    public static func keep(
        _ candidates: [Candidate],
        now: Date = Date(),
        calendar: Calendar = .current,
        cap: Int64 = maximumBytes
    ) -> Set<Date> {
        let sorted = candidates.sorted { $0.day > $1.day }
        var keep = Set<Date>()

        // A pin is never dropped, whatever else happens.
        for candidate in sorted where candidate.isPinned { keep.insert(candidate.day) }

        for candidate in sorted.prefix(dailies) { keep.insert(candidate.day) }

        keep.formUnion(lastOfEach(.weekOfYear, in: sorted, limit: weeklies, calendar: calendar))
        keep.formUnion(lastOfEach(.month, in: sorted, limit: monthlies, calendar: calendar))

        // Over the cap, the oldest unpinned monthly goes first: the recent
        // days are what anyone actually looks at.
        var total = sorted.filter { keep.contains($0.day) }.reduce(0) { $0 + $1.bytes }
        guard total > cap else { return keep }
        for candidate in sorted.reversed()
        where total > cap && keep.contains(candidate.day) && !candidate.isPinned {
            // Never drop the most recent day; without one there is no history
            // at all.
            guard candidate.day != sorted.first?.day else { continue }
            keep.remove(candidate.day)
            total -= candidate.bytes
        }
        return keep
    }

    /// The newest day in each of the last `limit` calendar periods.
    private static func lastOfEach(
        _ component: Calendar.Component,
        in sorted: [Candidate],
        limit: Int,
        calendar: Calendar
    ) -> Set<Date> {
        var seen: [DateComponents: Date] = [:]
        var order: [DateComponents] = []
        for candidate in sorted {
            let parts = calendar.dateComponents(
                component == .month ? [.year, .month] : [.yearForWeekOfYear, .weekOfYear],
                from: candidate.day
            )
            if seen[parts] == nil {
                seen[parts] = candidate.day
                order.append(parts)
            }
        }
        return Set(order.prefix(limit).compactMap { seen[$0] })
    }
}
