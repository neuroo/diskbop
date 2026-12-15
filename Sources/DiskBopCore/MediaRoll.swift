//
//  MediaRoll.swift
//  DiskBop
//

import Foundation

/// The strip of months above the grid.
///
/// Bars are bytes, months are by the date taken — and the months of items that
/// have no date taken are drawn hatched, from the date they were last changed,
/// because mixing the two silently would make the strip a guess rather than a
/// record.
public struct MediaRoll: Sendable, Equatable {

    public struct Month: Sendable, Equatable, Identifiable {
        /// Year × 12 + month, matching `MediaSet.month(of:)`.
        public let key: Int
        public let start: Date
        public let allocated: Int64
        public let photos: Int
        public let videos: Int
        /// Bytes that got here from a date changed rather than a date taken.
        public let byDateChanged: Int64

        public var id: Int { key }
        public var items: Int { photos + videos }
        /// Drawn hatched when any of it was filed by date changed.
        public var isHatched: Bool { byDateChanged > 0 }

        /// "August 2019 · 41 GiB · 2,300 photos · 14 videos"
        public var label: String {
            var parts = [start.formatted(.dateTime.month(.wide).year()), ByteText.short(allocated)]
            if photos > 0 {
                parts.append(photos == 1 ? "1 photo" : "\(photos.formatted()) photos")
            }
            if videos > 0 {
                parts.append(videos == 1 ? "1 video" : "\(videos.formatted()) videos")
            }
            return parts.joined(separator: " · ")
        }
    }

    public let months: [Month]
    public let total: Int64

    public static let empty = Self(months: [], total: 0)

    public init(months: [Month], total: Int64) {
        self.months = months
        self.total = total
    }

    /// Every month from the oldest in the location to the newest, including
    /// the empty ones in between, so a gap looks like a gap.
    public static func of(_ set: MediaSet, calendar: Calendar = .current) -> Self {
        guard !set.items.isEmpty else { return .empty }

        /// What one month adds up to while it is being counted.
        struct Counted {
            var bytes: Int64 = 0
            var photos = 0
            var videos = 0
            var changed: Int64 = 0
        }

        var byMonth: [Int: Counted] = [:]
        for item in set.items {
            let key = item.monthKey
            var month = byMonth[key] ?? Counted()
            month.bytes += item.allocated
            if item.isVideo { month.videos += 1 } else { month.photos += 1 }
            if !item.hasTakenDate { month.changed += item.allocated }
            byMonth[key] = month
        }

        guard let first = byMonth.keys.min(), let last = byMonth.keys.max() else { return .empty }
        var months: [Month] = []
        months.reserveCapacity(last - first + 1)
        for key in first...last {
            let counted = byMonth[key] ?? Counted()
            // Months run from 1 to 12. December is the final month of this
            // year even though its key divides evenly by twelve.
            let zeroBased = key - 1
            let components = DateComponents(year: zeroBased / 12, month: zeroBased % 12 + 1)
            guard let start = calendar.date(from: components) else { continue }
            months.append(Month(
                key: key,
                start: start,
                allocated: counted.bytes,
                photos: counted.photos,
                videos: counted.videos,
                byDateChanged: counted.changed
            ))
        }
        return Self(months: months, total: set.allocated)
    }
}

/// Which camera took what, from what Spotlight recorded.
///
/// Secondary to events on purpose: people ask "what was that trip" before they
/// ask "what came off the Sony".
public struct MediaSources: Sendable, Equatable {

    public struct Source: Sendable, Equatable, Identifiable {
        public let name: String
        public let allocated: Int64
        public let items: Int

        public var id: String { name }
    }

    public let sources: [Source]

    public static func of(_ set: MediaSet, table: MediaTable) -> Self {
        struct Count {
            var bytes: Int64 = 0
            var items = 0

            mutating func add(_ size: Int64) {
                bytes += size
                items += 1
            }
        }
        var byName: [String: Count] = [:]
        for item in set.items {
            let name: String
            if MediaSet.isScreenCapture(item) {
                name = item.isVideo ? "Screen recordings" : "Screenshots"
            } else if let index = item.entry?.camera, let camera = table.string(index) {
                name = camera
            } else {
                name = "No record"
            }
            byName[name, default: Count()].add(item.allocated)
        }
        return Self(sources: byName
            .map { Source(name: $0.key, allocated: $0.value.bytes, items: $0.value.items) }
            .sorted { $0.allocated > $1.allocated })
    }
}
