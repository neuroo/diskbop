//
//  MediaLens.swift
//  DiskBop
//

import Foundation

/// One way of looking at the photos and videos in a location.
///
/// Every lens is a plain test over the index and the media table, and every
/// one of them says underneath the grid how it decided. None of them says a
/// file is disposable, because none of them could know that: a lens narrows
/// what is on screen and nothing else.
public enum MediaLens: String, Sendable, CaseIterable, Identifiable {
    case all
    case videos
    case photos
    case screenRecordings
    case screenshots
    case bursts
    case sameShot
    case notOpenedInAYear
    case noOpenRecord
    case onlyInCloud
    case alsoElsewhere
    case notLookedAt

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .all: "All"
        case .videos: "Videos"
        case .photos: "Photos"
        case .screenRecordings: "Screen recordings"
        case .screenshots: "Screenshots"
        case .bursts: "Bursts"
        case .sameShot: "Same shot, other sizes"
        case .notOpenedInAYear: "Not opened in over a year"
        case .noOpenRecord: "No open record"
        case .onlyInCloud: "Only in iCloud"
        case .alsoElsewhere: "Also on another disk"
        case .notLookedAt: "Not looked at yet"
        }
    }

    /// How this lens decided, said under the grid. Never an assurance.
    public var note: String? {
        switch self {
        case .screenRecordings, .screenshots:
            "Found by their names and Spotlight's screen-capture mark."
        case .bursts:
            "Grouped by camera and time taken. DiskBop hasn't compared the pictures."
        case .sameShot:
            "Grouped by name. A different picture with the same name will be grouped too."
        case .notOpenedInAYear:
            "As far as macOS knows. Opening in some apps leaves no record."
        case .noOpenRecord:
            "macOS has no record of these being opened. That is not the same as never."
        case .onlyInCloud:
            "These take no room on this disk."
        case .alsoElsewhere:
            "Matches use the name, size and modification date. Check the contents before removing a file."
        default:
            nil
        }
    }
}

/// The photos and videos under a location, and the sets each lens picks out.
///
/// Built in one pass so the tab can paint from it, and rebuilt only when the
/// index or the table changes. Everything here is arithmetic over what is
/// already in memory: no file is opened and nothing is asked of the disk.
public struct MediaSet: Sendable {

    public struct Item: Sendable, Equatable, Identifiable {
        public let node: Int32
        public let fileID: UInt64
        public let name: String
        public let allocated: Int64
        public let logical: Int64
        /// The file's own last-changed date, which is all the index knows.
        public let modified: Int32
        public let isVideo: Bool
        public let isCloudOnly: Bool
        public let entry: MediaTable.Entry?
        /// Worked out once, when the set is built: Spotlight's mark, or a name
        /// that looks like one of the things that make screenshots. Every lens
        /// and the sources table ask about it, and deriving it each time cost
        /// more than everything else on the screen put together.
        public let isScreenCapture: Bool
        /// Year × 12 + month, in the month this is filed under.
        public let monthKey: Int

        public var id: Int32 { node }

        /// The date this is filed under: taken where it is known, changed
        /// where it is not. Which of the two is always said out loud.
        public var filedUnder: Int32 {
            entry?.hasTaken == true ? (entry?.taken ?? modified) : modified
        }

        public var hasTakenDate: Bool { entry?.hasTaken == true }
    }

    public let items: [Item]
    /// How many of them Spotlight had a record for, for the coverage line.
    public let withRecords: Int
    public let photoCount: Int
    public let videoCount: Int
    public let allocated: Int64
    /// Which index these items' node numbers belong to.
    ///
    /// The set is rebuilt whenever the screen's inputs change, but a button
    /// pressed on it is answered later — and "Read dates from the files" turns
    /// these node numbers into paths and opens them. A rescan in between would
    /// have it reading files nobody pointed at, which is the one thing that
    /// path must not do.
    public let generation: UInt64

    public init(items: [Item], generation: UInt64 = 0) {
        self.items = items
        self.generation = generation
        var records = 0, videos = 0
        var bytes: Int64 = 0
        for item in items {
            if item.entry != nil { records += 1 }
            if item.isVideo { videos += 1 }
            bytes += item.allocated
        }
        withRecords = records
        photoCount = items.count - videos
        videoCount = videos
        allocated = bytes
    }

    /// Everything in one location that is a photo or a video.
    ///
    /// Packages are skipped whole: a Photos library is one thing to the person
    /// who owns it, and the pictures inside it are that app's business.
    public static func of(
        _ inventory: Inventory,
        under scope: Int32 = 0,
        children: ChildIndex,
        table: MediaTable = MediaTable(),
        calendar: Calendar = .current,
        includeHidden: Bool = true
    ) -> Self {
        guard children.accounts(for: inventory), InventoryQuery.isNavigable(scope, in: inventory)
        else { return Self(items: []) }
        let months = YearTable(calendar: calendar)
        var items: [Item] = []
        var stack: [Int32] = [scope]
        while let node = stack.popLast() {
            if Task.isCancelled { return Self(items: []) }
            for child in children.children(of: node) {
                let at = Int(child)
                let flags = inventory.flags(of: at)
                if at & 4095 == 0, Task.isCancelled { return Self(items: []) }
                if !flags.isDisjoint(with: [.removed, .symbolicLink, .insidePackage]) { continue }
                if !includeHidden, !flags.isDisjoint(with: .hiddenTree) { continue }
                if flags.contains(.directory) {
                    if !flags.contains(.package) { stack.append(child) }
                    continue
                }
                let kind = inventory.fileKind(of: at)
                guard kind == .image || kind == .video else { continue }
                let id = inventory.fileID[at]
                let entry = table.currentEntry(id, modified: inventory.modified[at])
                let name = inventory.name(of: at)
                let filedUnder = entry?.hasTaken == true
                    ? (entry?.taken ?? inventory.modified[at])
                    : inventory.modified[at]
                items.append(Item(
                    node: child,
                    fileID: id,
                    name: name,
                    allocated: inventory.allocatedSize[at],
                    logical: inventory.logicalSize[at],
                    modified: inventory.modified[at],
                    isVideo: kind == .video,
                    isCloudOnly: flags.contains(.dataless),
                    entry: entry,
                    isScreenCapture: entry?.isScreenCapture == true
                        || MediaGrouping.looksLikeScreenCapture(name),
                    monthKey: months.monthKey(of: filedUnder)
                ))
            }
        }
        items.sort { $0.allocated > $1.allocated }
        return Self(items: items, generation: inventory.generation)
    }
}
