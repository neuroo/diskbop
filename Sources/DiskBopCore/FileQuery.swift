//
//  FileQuery.swift
//  DiskBopCore
//

import Foundation

/// What the controls above the results ask for. Every part combines with AND,
/// and all of it runs against the index — changing a filter never touches the
/// filesystem.
public struct FileQuery: Sendable, Equatable {

    /// Last changed means the file's content modification time. Not when it
    /// was last opened, not when it was created, not when its permissions were
    /// touched. A file copied yesterday keeps the date it had before the copy,
    /// so an old date is a fact about the file and never evidence that nobody
    /// wants it.
    public enum Age: Sendable, Equatable {
        case any
        case olderThan(months: Int)
        case before(Date)
        /// A whole year, from inclusive to exclusive. What clicking a stratum
        /// sets.
        case between(from: Date, to: Date)
        /// Files whose date the filesystem could not report. Its own choice,
        /// because an unknown date must never quietly satisfy "older than".
        case unknown
    }

    public enum Sort: String, Sendable, CaseIterable {
        case largestFirst
        case oldestFirst

        public var label: String {
            switch self {
            case .largestFirst: "Largest first"
            case .oldestFirst: "Oldest first"
            }
        }
    }

    public var age: Age = .any
    /// The minimum the person asked for, in the controls.
    public var minimumBytes: Int64 = 0
    /// The floor below which nothing is listed at all, from settings rather
    /// than from the controls.
    ///
    /// A disk has tens of thousands of files that are a few kilobytes each and
    /// nobody is looking for them. Hiding them by default is what makes a
    /// folder listing readable — and the count of what was hidden is reported,
    /// so the list never quietly omits things without saying so.
    public var minimumVisibleBytes: Int64 = 0
    /// `nil` means any kind. Empty means nothing matches, which is a state the
    /// controls can produce and the results have to show honestly.
    public var kinds: Set<FileKind>?
    /// Whether this file turns up somewhere else as well.
    public enum Elsewhere: String, Sendable, CaseIterable, Equatable {
        case any
        case onAnotherDisk
        case onThisDisk
        case nowhereElse

        public var label: String {
            switch self {
            case .any: "Anywhere"
            case .onAnotherDisk: "Has a twin on another disk"
            case .onThisDisk: "Has a twin on this disk"
            case .nowhereElse: "No twin on the disks DiskBop knows"
            }
        }
    }

    public var elsewhere: Elsewhere = .any
    /// When a list is opened from Compare, only the chosen counterpart counts.
    public var comparisonDisk: VolumeIdentity?
    public var sort: Sort = .largestFirst
    public var searchText: String = ""
    public var includeHidden = false
    /// Where to look. The root of the scanned scope by default.
    public var scope: Int32 = 0

    public init() {}

    /// Anything that narrows *which* files are of interest.
    ///
    /// This is what decides between the app's two modes: with nothing set, a
    /// folder is browsed and its contents listed; with anything set, the whole
    /// folder is searched, recursively. Sort order and whether hidden files
    /// show are not narrowing — they apply to both — so neither belongs here.
    public var isSearching: Bool {
        age != .any || minimumBytes > 0 || kinds != nil || !searchText.isEmpty
            || elsewhere != .any
    }

    /// The size an item has to reach to be listed at all.
    public var visibilityFloor: Int64 { max(minimumBytes, minimumVisibleBytes) }

    /// Whether the controls are showing anything other than their defaults.
    public var isFiltering: Bool { isSearching || includeHidden }

    /// Resolved once per query, in the user's calendar and time zone, so
    /// "6 months" means six months where they live rather than 180 × 86400
    /// seconds from now.
    /// The window an age filter allows, as reference seconds. `nil` bounds are
    /// open ends.
    func window(now: Date = Date(), calendar: Calendar = .current) -> (from: Int32?, to: Int32?)? {
        switch age {
        case .any, .unknown:
            return nil
        case .between(let from, let to):
            return (
                Int32(clamping: Int64(from.timeIntervalSinceReferenceDate.rounded(.down))),
                Int32(clamping: Int64(to.timeIntervalSinceReferenceDate.rounded(.down)))
            )
        default:
            return (nil, cutoff(now: now, calendar: calendar))
        }
    }

    func cutoff(now: Date = Date(), calendar: Calendar = .current) -> Int32? {
        switch age {
        case .any, .unknown, .between:
            nil
        case .olderThan(let months):
            Int32(clamping: Int64(
                (calendar.date(byAdding: .month, value: -months, to: now) ?? now)
                    .timeIntervalSinceReferenceDate.rounded(.down)
            ))
        case .before(let date):
            // Exclusive, and taken from the start of that day: "before 1 March"
            // must not include something changed on 1 March.
            Int32(clamping: Int64(
                calendar.startOfDay(for: date).timeIntervalSinceReferenceDate.rounded(.down)
            ))
        }
    }
}

/// What a query found. The two totals are about the matched files and are
/// deliberately not called free space: moving them to Trash does not by itself
/// make storage available, and shared, cloned or sparse bytes are not owed
/// back to anyone.
public struct QueryResults: Sendable {
    public let nodes: [Int32]
    public let matchCount: Int
    public let matchedLogical: Int64
    public let matchedAllocated: Int64
    /// True when more matched than were returned, so the list can say so
    /// rather than look like the whole answer.
    public let hasMore: Bool
    /// How many items were left out for being under the size floor. Shown, so
    /// a short list is never mistaken for a complete one.
    public let hiddenBelowFloor: Int
    /// Files and packages listed separately by the Space view.
    public let separateLeaves: Int
    public let duration: TimeInterval

    public static let none = Self(
        nodes: [],
        matchCount: 0,
        matchedLogical: 0,
        matchedAllocated: 0,
        hasMore: false,
        hiddenBelowFloor: 0,
        separateLeaves: 0,
        duration: 0
    )
}
