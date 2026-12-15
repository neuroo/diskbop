//
//  MediaQuery.swift
//  DiskBop
//

import Foundation

/// Applying a lens, a month selection and the ordinary filters to a media set.
///
/// Kept apart from the set itself so that changing a lens is arithmetic over
/// something already in memory rather than another walk of the tree, which is
/// what makes the chips feel instant.
public struct MediaQuery: Sendable, Equatable {

    public enum Sort: String, Sendable, CaseIterable {
        case largest
        case newestTaken
        case oldestTaken
        case longest
        case leastRecentlyOpened

        public var label: String {
            switch self {
            case .largest: "Largest first"
            case .newestTaken: "Newest taken"
            case .oldestTaken: "Oldest taken"
            case .longest: "Longest"
            case .leastRecentlyOpened: "Least recently opened"
            }
        }
    }

    public var lens: MediaLens = .all
    public var sort: Sort = .largest
    /// Months chosen on the roll, as year * 12 + month. Empty means all.
    public var months: Set<Int> = []
    public var searchText = ""
    public var minimumBytes: Int64 = 0

    public init() {}

    public var isNarrowed: Bool {
        lens != .all || !months.isEmpty || !searchText.isEmpty || minimumBytes > 0
    }
}

/// What a lens and a month selection leave on screen.
public struct MediaResults: Sendable {
    public let items: [MediaSet.Item]
    public let stacks: [MediaGrouping.Stack]
    /// Total in the location before the lens, so a heading can say "41 of 412"
    /// rather than letting an event look smaller than it is.
    public let ofTotal: Int
    public let allocated: Int64

    public init(
        items: [MediaSet.Item],
        stacks: [MediaGrouping.Stack],
        ofTotal: Int,
        allocated: Int64
    ) {
        self.items = items
        self.stacks = stacks
        self.ofTotal = ofTotal
        self.allocated = allocated
    }
}

extension MediaSet {

    /// Runs one query over this set.
    ///
    /// `twins` answers "is this on another disk" and is optional: without the
    /// tables built, that lens simply has nothing to show rather than
    /// guessing.
    public func run(
        _ query: MediaQuery,
        in inventory: Inventory,
        twins: Twins.Index? = nil,
        disk: VolumeIdentity? = nil,
        now: Date = Date()
    ) -> MediaResults {
        var stacks: [MediaGrouping.Stack] = []
        var wanted: Set<Int32>?

        switch query.lens {
        case .bursts:
            stacks = MediaGrouping.bursts(in: self)
            wanted = Set(stacks.flatMap(\.members))
        case .sameShot:
            stacks = MediaGrouping.sameShot(in: self)
            wanted = Set(stacks.flatMap(\.members))
        default:
            wanted = nil
        }

        let elsewhere = Elsewhere(twins: twins, disk: disk, inventory: inventory)
        let yearAgo = Inventory.referenceSeconds(
            fromUnix: Int64(now.addingTimeInterval(-365 * 86_400).timeIntervalSince1970)
        )
        let search = query.searchText.lowercased()

        var kept = items.filter { item in
            if let wanted, !wanted.contains(item.node) { return false }
            if item.allocated < query.minimumBytes, !item.isCloudOnly { return false }
            if !search.isEmpty, !item.name.lowercased().contains(search) { return false }
            if !query.months.isEmpty, !query.months.contains(Self.month(of: item)) { return false }
            return passes(item, lens: query.lens, yearAgo: yearAgo, elsewhere: elsewhere)
        }
        Self.sort(&kept, by: query.sort)

        return MediaResults(
            items: kept,
            stacks: stacks,
            ofTotal: items.count,
            allocated: kept.reduce(0) { $0 + $1.allocated }
        )
    }

    /// What a lens needs to answer beyond the item itself.
    private struct Elsewhere {
        let twins: Twins.Index?
        let disk: VolumeIdentity?
        let inventory: Inventory

        init(twins: Twins.Index?, disk: VolumeIdentity?, inventory: Inventory) {
            self.disk = disk
            self.inventory = inventory
            self.twins = disk.flatMap { twins?.hasOtherDisk(than: $0) == true ? twins : nil }
        }

        func hasOtherCopy(_ node: Int32) -> Bool {
            guard let twins, let disk else { return false }
            return twins.matches(.onAnotherDisk, node: Int(node), in: inventory, on: disk)
        }
    }

    /// Whether one item is what a lens is looking for.
    private func passes(
        _ item: Item,
        lens: MediaLens,
        yearAgo: Int32,
        elsewhere: Elsewhere
    ) -> Bool {
        switch lens {
        case .all, .bursts, .sameShot:
            true
        case .videos:
            item.isVideo
        case .photos:
            !item.isVideo
        case .screenRecordings:
            item.isVideo && Self.isScreenCapture(item)
        case .screenshots:
            !item.isVideo && Self.isScreenCapture(item)
        case .notOpenedInAYear:
            item.entry?.hasOpenRecord == true && (item.entry?.lastOpened ?? 0) < yearAgo
        case .noOpenRecord:
            item.entry?.hasOpenRecord != true
        case .onlyInCloud:
            item.isCloudOnly
        case .alsoElsewhere:
            elsewhere.hasOtherCopy(item.node)
        case .notLookedAt:
            item.entry?.wasLookedAt != true
        }
    }

    private static func sort(_ items: inout [Item], by sort: MediaQuery.Sort) {
        switch sort {
        case .largest:
            items.sort { $0.allocated > $1.allocated }
        case .newestTaken:
            items.sort { takenOrder($0) > takenOrder($1) }
        case .oldestTaken:
            items.sort { takenOrder($0, unknownLast: true) < takenOrder($1, unknownLast: true) }
        case .longest:
            items.sort { ($0.entry?.duration ?? 0) > ($1.entry?.duration ?? 0) }
        case .leastRecentlyOpened:
            // Known values first, oldest at the top; "no record" at the end,
            // where the grid labels it.
            items.sort { left, right in
                let leftKnown = left.entry?.hasOpenRecord == true
                let rightKnown = right.entry?.hasOpenRecord == true
                if leftKnown != rightKnown { return leftKnown }
                return (left.entry?.lastOpened ?? 0) < (right.entry?.lastOpened ?? 0)
            }
        }
    }

    /// How many each lens would show, in one pass.
    ///
    /// The chips all carry a count, and working each one out by running its
    /// lens meant twelve filters and twelve sorts over the whole location —
    /// two hundred milliseconds of a screen that has not drawn yet. Counting
    /// needs no order and no array: it is one walk and twelve tallies.
    public func counts(
        in inventory: Inventory,
        twins: Twins.Index? = nil,
        disk: VolumeIdentity? = nil,
        now: Date = Date()
    ) -> [MediaLens: Int] {
        var counts: [MediaLens: Int] = [:]
        let yearAgo = Inventory.referenceSeconds(
            fromUnix: Int64(now.addingTimeInterval(-365 * 86_400).timeIntervalSince1970)
        )
        let elsewhere = Elsewhere(twins: twins, disk: disk, inventory: inventory)

        counts[.all] = items.count
        // The two grouped lenses are the only ones that need more than the
        // item in front of them, and each is one pass of its own.
        counts[.bursts] = MediaGrouping.bursts(in: self).reduce(0) { $0 + $1.count }
        counts[.sameShot] = MediaGrouping.sameShot(in: self).reduce(0) { $0 + $1.count }

        var videos = 0, photos = 0, recordings = 0, screenshots = 0
        var stale = 0, noRecord = 0, cloud = 0, matched = 0, unseen = 0
        for item in items {
            if item.isVideo { videos += 1 } else { photos += 1 }
            if item.isScreenCapture {
                if item.isVideo { recordings += 1 } else { screenshots += 1 }
            }
            if let entry = item.entry, entry.hasOpenRecord {
                if entry.lastOpened < yearAgo { stale += 1 }
            } else {
                noRecord += 1
            }
            if item.isCloudOnly { cloud += 1 }
            if item.entry?.wasLookedAt != true { unseen += 1 }
            if elsewhere.hasOtherCopy(item.node) { matched += 1 }
        }

        counts[.videos] = videos
        counts[.photos] = photos
        counts[.screenRecordings] = recordings
        counts[.screenshots] = screenshots
        counts[.notOpenedInAYear] = stale
        counts[.noOpenRecord] = noRecord
        counts[.onlyInCloud] = cloud
        counts[.alsoElsewhere] = matched
        counts[.notLookedAt] = unseen
        return counts
    }

    /// Spotlight's mark first, the name second: a disk macOS has not indexed
    /// still has screenshots on it. Decided when the set was built.
    static func isScreenCapture(_ item: Item) -> Bool { item.isScreenCapture }

    /// Year × 12 + month, in the month the item is filed under.
    public static func month(of item: Item) -> Int { item.monthKey }

    private static func takenOrder(_ item: Item, unknownLast: Bool = false) -> Int64 {
        guard let entry = item.entry, entry.hasTaken else {
            return unknownLast ? Int64(Int32.max) : Int64(Int32.min)
        }
        return Int64(entry.taken)
    }
}
