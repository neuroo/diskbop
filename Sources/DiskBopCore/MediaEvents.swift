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
        public func narrowed(to kept: Set<Int32>, in inventory: Inventory? = nil) -> Self? {
            let surviving = nodes.filter { kept.contains($0) }
            guard !surviving.isEmpty else { return nil }
            if let inventory, surviving.count < nodes.count {
                var bytes: Int64 = 0
                var videoCount = 0
                for node in surviving {
                    let at = Int(node)
                    guard at > 0, at < inventory.count else { return nil }
                    bytes += inventory.allocatedSize[at]
                    if inventory.fileKind(of: at) == .video { videoCount += 1 }
                }
                // The most common camera and folder in the unfiltered event
                // may not occur in the visible subset at all.
                return Self(
                    id: id,
                    grouping: grouping,
                    from: from,
                    to: to,
                    nodes: surviving,
                    photos: surviving.count - videoCount,
                    videos: videoCount,
                    allocated: bytes,
                    camera: nil,
                    folder: nil,
                    ofTotal: ofTotal ?? nodes.count
                )
            }
            var narrowed = self
            narrowed.ofTotal = ofTotal ?? nodes.count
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

    /// Keep the media rows in one place. Only dates and positions need to
    /// move when ordering a large library by capture time.
    public static func of(
        _ set: MediaSet,
        in inventory: Inventory,
        table: MediaTable = MediaTable()
    ) -> [Event] {
        var dated: [(taken: Int32, position: Int)] = []
        var undated: [Int] = []
        for (position, item) in set.items.enumerated() {
            if let entry = item.entry, entry.hasTaken {
                dated.append((entry.taken, position))
            } else {
                undated.append(position)
            }
        }
        dated.sort { $0.taken < $1.taken }

        var events: [Event] = []
        var run: [Int] = []
        var loose: [Int] = []

        func closeRun() {
            guard !run.isEmpty else { return }
            if run.count >= minimumItems {
                events.append(make(run, from: set, grouping: .run, in: inventory, table: table))
            } else {
                loose.append(contentsOf: run)
            }
            run.removeAll(keepingCapacity: true)
        }

        // Two valid capture dates can be more than Int32.max seconds apart.
        var previous: TimeInterval?
        for capture in dated {
            let time = TimeInterval(capture.taken)
            if let previous, time - previous > gap { closeRun() }
            run.append(capture.position)
            previous = time
        }
        closeRun()

        events.append(contentsOf: leftovers(loose, undated, from: set, in: inventory, table: table))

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
        _ loose: [Int],
        _ undated: [Int],
        from set: MediaSet,
        in inventory: Inventory,
        table: MediaTable
    ) -> [Event] {
        var events: [Event] = []
        let byMonth = Dictionary(grouping: loose) { set.items[$0].monthKey }
        for positions in byMonth.values {
            events.append(make(positions, from: set, grouping: .month, in: inventory, table: table))
        }

        // Grouped by the folder's node rather than by its path: building a
        // path per file is half a second on a big camera roll, and the path is
        // only needed once per group.
        let byFolder = Dictionary(grouping: undated) { position in
            inventory.parent[Int(set.items[position].node)]
        }
        for (folder, positions) in byFolder {
            let name = folder >= 0 ? inventory.name(of: Int(folder)) : inventory.rootPath
            events.append(make(positions, from: set, grouping: .folder(name), in: inventory, table: table))
        }
        return events
    }

    private static func make(
        _ positions: [Int],
        from set: MediaSet,
        grouping: Event.Grouping,
        in inventory: Inventory,
        table: MediaTable
    ) -> Event {
        var earliest = Int32.max
        var latest = Int32.min
        var videos = 0
        var allocated: Int64 = 0
        var cameras: [Int32: Int] = [:]
        var folders: [Int32: Int] = [:]
        var members: [(allocated: Int64, node: Int32)] = []
        members.reserveCapacity(positions.count)
        for position in positions {
            let item = set.items[position]
            earliest = min(earliest, item.filedUnder)
            latest = max(latest, item.filedUnder)
            if item.isVideo { videos += 1 }
            allocated += item.allocated
            if let camera = item.entry?.camera, camera >= 0 { cameras[camera, default: 0] += 1 }
            let parent = inventory.parent[Int(item.node)]
            if parent >= 0 { folders[parent, default: 0] += 1 }
            members.append((item.allocated, item.node))
        }
        members.sort { $0.allocated > $1.allocated }

        let leading = cameras.max { $0.value < $1.value }
        let camera = leading.flatMap { entry -> String? in
            guard entry.value * 2 > positions.count else { return nil }
            return table.string(entry.key)
        }
        let folder = folders.max { $0.value < $1.value }.map { node, _ in
            inventory.path(of: Int(node)).split(separator: "/").suffix(2).joined(separator: "/")
        }

        let first = positions.first.map { set.items[$0].fileID } ?? 0
        return Event(
            id: "\(earliest)-\(first)-\(positions.count)",
            grouping: grouping,
            from: Date(timeIntervalSinceReferenceDate: TimeInterval(earliest)),
            to: Date(timeIntervalSinceReferenceDate: TimeInterval(latest)),
            nodes: members.map(\.node),
            photos: positions.count - videos,
            videos: videos,
            allocated: allocated,
            camera: camera,
            folder: folder
        )
    }
}
