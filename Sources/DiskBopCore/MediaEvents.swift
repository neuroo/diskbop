//
//  MediaEvents.swift
//  DiskBop
//

import Foundation

/// Trips, not months.
///
/// People remember "the Lisbon trip" and "the wedding footage". They do not
/// remember "August" and they certainly do not remember
/// "Downloads/Camera dump 3". An event is a run of shots with no gap longer
/// than a day, which is what a trip looks like from the outside.
public enum MediaEvents {

    /// A day. Longer and two trips in one week join up; shorter and a day at
    /// home splits a weekend in half.
    public static let gap: TimeInterval = 86_400

    /// Fewer than five and it is not an event, it is a few photos. Those go
    /// into the month they belong to.
    public static let minimumItems = 5

    public struct Event: Sendable, Equatable, Identifiable {
        public enum Grouping: Sendable, Equatable {
            /// A run of shots by the date they were taken.
            case run
            /// The leftovers of one month, by date taken.
            case month
            /// Items with no date taken at all, grouped by where they are.
            case folder(String)
        }

        public let id: String
        public let grouping: Grouping
        public let from: Date
        public let to: Date
        public internal(set) var nodes: [Int32]
        public let photos: Int
        public let videos: Int
        public let allocated: Int64
        /// The camera behind most of it, where one camera took most of it.
        public let camera: String?
        /// Where most of it lives, as a path, for the "in Downloads/…" line.
        public let folder: String?

        public var count: Int { nodes.count }

        /// "3 to 9 August 2019", or one date when it all happened in a day.
        public var title: String {
            if case .folder(let name) = grouping { return name }
            let calendar = Calendar.current
            if calendar.isDate(from, inSameDayAs: to) {
                return from.formatted(date: .long, time: .omitted)
            }
            if case .month = grouping {
                return from.formatted(.dateTime.month(.wide).year())
            }
            let sameMonth = calendar.dateComponents([.year, .month], from: from)
                == calendar.dateComponents([.year, .month], from: to)
            let start = sameMonth
                ? "\(calendar.component(.day, from: from))"
                : from.formatted(.dateTime.day().month(.wide))
            return "\(start) to \(to.formatted(.dateTime.day().month(.wide).year()))"
        }

        /// How many this event holds in full, when a lens is showing only
        /// some of them. An event must never look smaller than it is.
        public var ofTotal: Int?

        /// The same event with only the items a lens kept.
        ///
        /// Events belong to the location, not to the lens: grouping them again
        /// for every chip meant sorting two hundred thousand items on each
        /// click. Narrowing is a set lookup, and it is also what lets a
        /// heading say "41 of 412" rather than looking like a smaller trip.
        public func narrowed(to kept: Set<Int32>) -> Self? {
            let surviving = nodes.filter { kept.contains($0) }
            guard !surviving.isEmpty else { return nil }
            var narrowed = self
            narrowed.ofTotal = nodes.count
            narrowed.nodes = surviving
            return narrowed
        }

        /// "412 photos, 14 videos · 41 GiB · iPhone 12 · in Downloads/Camera dump 3"
        public var subtitle: String {
            var parts: [String] = []
            if photos > 0 { parts.append(photos == 1 ? "1 photo" : "\(photos.formatted()) photos") }
            if videos > 0 { parts.append(videos == 1 ? "1 video" : "\(videos.formatted()) videos") }
            var counted = parts.joined(separator: ", ")
            if let ofTotal, ofTotal > nodes.count {
                counted = "\(nodes.count.formatted()) of \(ofTotal.formatted()) · \(counted)"
            }
            var line = [counted, ByteText.short(allocated)]
            if let camera { line.append(camera) }
            if let folder { line.append("in \(folder)") }
            return line.joined(separator: " · ")
        }

        /// What a grouping is, said plainly where it is not the usual one.
        public var groupingNote: String? {
            switch grouping {
            case .run: nil
            case .month: "Too few together to be a trip, so these are grouped by month."
            case .folder: "These have no date taken, so they are grouped by where they are."
            }
        }
    }

    /// Groups one set into events.
    ///
    public static func of(
        _ set: MediaSet,
        in inventory: Inventory,
        table: MediaTable = MediaTable()
    ) -> [Event] {
        let dated = set.items
            .filter(\.hasTakenDate)
            .sorted { ($0.entry?.taken ?? 0) < ($1.entry?.taken ?? 0) }
        let undated = set.items.filter { !$0.hasTakenDate }

        var events: [Event] = []
        var run: [MediaSet.Item] = []
        var loose: [MediaSet.Item] = []

        func closeRun() {
            defer { run.removeAll(keepingCapacity: true) }
            guard !run.isEmpty else { return }
            if run.count >= minimumItems {
                events.append(make(run, grouping: .run, in: inventory, table: table))
            } else {
                loose.append(contentsOf: run)
            }
        }

        for item in dated {
            guard let last = run.last else {
                run = [item]
                continue
            }
            let step = TimeInterval((item.entry?.taken ?? 0) - (last.entry?.taken ?? 0))
            if step <= gap {
                run.append(item)
            } else {
                closeRun()
                run = [item]
            }
        }
        closeRun()

        events.append(contentsOf: leftovers(loose, undated, in: inventory, table: table))

        // Trips first, newest first; the month leftovers after them; and the
        // ones with no date at all last, because "we don't know when" is not
        // a place in a timeline.
        return events.sorted { left, right in
            let leftRank = rank(left.grouping)
            let rightRank = rank(right.grouping)
            if leftRank != rightRank { return leftRank < rightRank }
            return left.from > right.from
        }
    }

    private static func rank(_ grouping: Event.Grouping) -> Int {
        switch grouping {
        case .run: 0
        case .month: 1
        case .folder: 2
        }
    }

    /// The two groups that are not trips: shots too few to be one, by month,
    /// and shots with no date at all, by where they are.
    private static func leftovers(
        _ loose: [MediaSet.Item],
        _ undated: [MediaSet.Item],
        in inventory: Inventory,
        table: MediaTable
    ) -> [Event] {
        var events: [Event] = []
        let calendar = Calendar.current
        let byMonth = Dictionary(grouping: loose) { item in
            calendar.dateComponents(
                [.year, .month],
                from: Date(timeIntervalSinceReferenceDate: TimeInterval(item.entry?.taken ?? 0))
            )
        }
        for (_, items) in byMonth {
            events.append(make(items, grouping: .month, in: inventory, table: table))
        }

        // Grouped by the folder's node rather than by its path: building a
        // path per file is half a second on a big camera roll, and the path is
        // only needed once per group.
        let byFolder = Dictionary(grouping: undated) { item -> Int32 in
            inventory.parent[Int(item.node)]
        }
        for (folder, items) in byFolder {
            let name = folder >= 0 ? inventory.name(of: Int(folder)) : inventory.rootPath
            events.append(make(items, grouping: .folder(name), in: inventory, table: table))
        }
        return events
    }

    private static func make(
        _ items: [MediaSet.Item],
        grouping: Event.Grouping,
        in inventory: Inventory,
        table: MediaTable
    ) -> Event {
        let stamps = items.map(\.filedUnder).sorted()
        let from = Date(timeIntervalSinceReferenceDate: TimeInterval(stamps.first ?? 0))
        let to = Date(timeIntervalSinceReferenceDate: TimeInterval(stamps.last ?? 0))

        // The camera that took most of it, named only when it took most of it.
        var cameras: [Int32: Int] = [:]
        for item in items where item.entry?.camera ?? -1 >= 0 {
            cameras[item.entry?.camera ?? -1, default: 0] += 1
        }
        let leading = cameras.max { $0.value < $1.value }
        let camera = leading.flatMap { entry -> String? in
            guard entry.value * 2 > items.count else { return nil }
            return table.string(entry.key)
        }

        // The folder most of it is in, by node. One path is built at the end,
        // for the one that won.
        var folders: [Int32: Int] = [:]
        for item in items {
            let parent = inventory.parent[Int(item.node)]
            guard parent >= 0 else { continue }
            folders[parent, default: 0] += 1
        }
        let folder = folders.max { $0.value < $1.value }.map { node, _ in
            inventory.path(of: Int(node)).split(separator: "/").suffix(2).joined(separator: "/")
        }

        return Event(
            id: "\(stamps.first ?? 0)-\(items.first?.fileID ?? 0)-\(items.count)",
            grouping: grouping,
            from: from,
            to: to,
            nodes: items.sorted { $0.allocated > $1.allocated }.map(\.node),
            photos: items.count { !$0.isVideo },
            videos: items.count(where: \.isVideo),
            allocated: items.reduce(0) { $0 + $1.allocated },
            camera: camera,
            folder: folder
        )
    }
}
