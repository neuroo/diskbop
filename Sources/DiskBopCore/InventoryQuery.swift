//
//  InventoryQuery.swift
//  DiskBopCore
//

import Foundation

/// Runs a `FileQuery` over an `Inventory`.
///
/// One pass over the columns the filter actually reads, holding only the best
/// `limit` results in a small heap rather than sorting everything that matched.
/// A million entries touch about 18 MB of memory that way instead of sorting a
/// million-element array, which is what keeps changing a filter instant.
///
/// Nothing here goes near the filesystem. That is the point of the index: the
/// controls are a view of what was already read.
public enum InventoryQuery {

    public static func run(
        _ query: FileQuery,
        on inventory: Inventory,
        limit: Int = 500,
        now: Date = Date(),
        calendar: Calendar = .current,
        twins: Twins.Index? = nil,
        disk: VolumeIdentity? = nil
    ) -> QueryResults {
        guard !inventory.isEmpty else { return .none }
        let started = DispatchTime.now()

        let predicate = Predicate(query, now: now, calendar: calendar)
        let scope = Int(query.scope)
        let needle = SearchNeedle(query.searchText)

        var heap = BoundedHeap(limit: limit, sort: query.sort)
        var belowFloor = 0
        var matchCount = 0
        var matchedLogical: Int64 = 0
        var matchedAllocated: Int64 = 0

        // The columns are bound once for the whole search. Reaching them
        // through `Inventory` per node is a trip through a struct to a buffer
        // that has not moved, and a search of five drawer disks makes five
        // million of them: 14.7 ms became 8.9.
        needle.bound { needle in
        inventory.withColumns { columns in
            for node in 1..<columns.count {
                guard predicate.accepts(node, in: columns) else { continue }
                if columns.allocatedSize[node] < predicate.floor {
                    belowFloor += 1
                    continue
                }
                // The name check before the scope walk: comparing a few bytes
                // rejects most entries outright, where establishing that a node
                // is inside a folder costs a walk up to the root.
                if !needle.isEmpty, !needle.matches(node, in: columns, inventory) { continue }
                if scope > 0, !isDescendant(node, of: scope, in: columns) { continue }
                // Last, because it is the most expensive question to ask and the
                // cheap ones have already thrown most rows away.
                if query.elsewhere != .any {
                    guard let twins, let disk,
                          twins.matches(query.elsewhere, node: node, in: inventory, on: disk) else {
                        continue
                    }
                }

                let size = columns.allocatedSize[node]
                matchCount += 1
                matchedLogical += columns.logicalSize[node]
                matchedAllocated += size
                heap.offer(node: Int32(node), size: size, modified: columns.modified[node])
            }
        }
        }

        let elapsed = DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds
        return QueryResults(
            nodes: heap.sorted(),
            matchCount: matchCount,
            matchedLogical: matchedLogical,
            matchedAllocated: matchedAllocated,
            hasMore: matchCount > heap.count,
            hiddenBelowFloor: belowFloor,
            duration: Double(elapsed) / 1e9
        )
    }

    /// Walking up is cheaper than marking a subtree, and a tree is shallow.
    private static func isDescendant(_ node: Int, of ancestor: Int, in columns: InventoryColumns) -> Bool {
        var current = node
        while current > 0 {
            if current == ancestor { return true }
            current = Int(columns.parent[current])
        }
        return ancestor == 0
    }
}

/// Everything the filter asks of one entry, resolved once so the loop does
/// arithmetic rather than interpretation.
private struct Predicate {
    /// Counted separately from the rest of the predicate, so the list can say
    /// how many items it left out for being small.
    let floor: Int64
    let window: (from: Int32?, to: Int32?)?
    let wantsUnknownDates: Bool
    let kinds: UInt32?
    let includeHidden: Bool

    init(_ query: FileQuery, now: Date, calendar: Calendar) {
        floor = query.visibilityFloor
        window = query.window(now: now, calendar: calendar)
        wantsUnknownDates = query.age == .unknown
        kinds = query.kinds.map { set in set.reduce(into: UInt32(0)) { $0 |= 1 << $1.rawValue } }
        includeHidden = query.includeHidden
    }

    func accepts(_ node: Int, in columns: InventoryColumns) -> Bool {
        let flags = Inventory.Flags(rawValue: columns.flags[node])
        if flags.contains(.removed) { return false }
        // Directories are navigation, not results. A package is the exception:
        // macOS shows it as one item, so it is one result, and what is inside
        // it is never offered separately.
        if flags.contains(.directory), !flags.contains(.package) { return false }
        if flags.contains(.insidePackage) || flags.contains(.symbolicLink) { return false }
        if flags.contains(.hidden), !includeHidden { return false }
        if let kinds, kinds & (1 << UInt32(columns.kind[node])) == 0 { return false }

        let modified = columns.modified[node]
        if wantsUnknownDates { return modified == Inventory.unknownDate }
        guard let window else { return true }
        // An unknown date is never old enough, and never inside a year. Saying
        // otherwise would sweep files into a review list on the strength of a
        // date nobody has.
        guard modified != Inventory.unknownDate else { return false }
        if let from = window.from, modified < from { return false }
        if let to = window.to, modified >= to { return false }
        return true
    }
}

/// Keeps the best `limit` entries seen so far, and nothing else.
private struct BoundedHeap {
    /// The worst entry sits at the root, so the common case — an entry that
    /// does not belong in the results — costs one comparison.
    private struct Slot {
        var node: Int32
        var rank: Int64
    }

    private var slots: [Slot] = []
    private let limit: Int
    private let ascending: Bool

    init(limit: Int, sort: FileQuery.Sort) {
        self.limit = max(1, limit)
        // Largest first wants the largest sizes, so the root holds the
        // smallest. Oldest first wants the earliest dates, so the root holds
        // the latest, and the rank is negated to reuse one comparison.
        self.ascending = sort == .oldestFirst
        slots.reserveCapacity(self.limit)
    }

    var count: Int { slots.count }

    mutating func offer(node: Int32, size: Int64, modified: Int32) {
        // Oldest first sorts by date, negated so one comparison serves both
        // orders. A file with no date is not the oldest file — it is a file
        // nobody can place — so it ranks below every dated one and appears at
        // the end of the list rather than the top of it.
        let rank: Int64
        if ascending {
            rank = modified == Inventory.unknownDate ? Int64.min : -Int64(modified)
        } else {
            rank = size
        }
        if slots.count < limit {
            slots.append(Slot(node: node, rank: rank))
            siftUp(from: slots.count - 1)
        } else if rank > slots[0].rank {
            slots[0] = Slot(node: node, rank: rank)
            siftDown(from: 0)
        }
    }

    func sorted() -> [Int32] {
        slots.sorted { $0.rank > $1.rank }.map(\.node)
    }

    private mutating func siftUp(from start: Int) {
        var child = start
        while child > 0 {
            let parent = (child - 1) / 2
            guard slots[child].rank < slots[parent].rank else { break }
            slots.swapAt(child, parent)
            child = parent
        }
    }

    private mutating func siftDown(from start: Int) {
        var parent = start
        while true {
            let left = parent * 2 + 1
            guard left < slots.count else { break }
            let right = left + 1
            var smallest = left
            if right < slots.count, slots[right].rank < slots[left].rank { smallest = right }
            guard slots[smallest].rank < slots[parent].rank else { break }
            slots.swapAt(smallest, parent)
            parent = smallest
        }
    }
}

/// Case-insensitive substring search over the packed names.
///
/// The common case — an ASCII query — is matched against the raw bytes, so a
/// search does not build a million `String`s to throw them away. A query with
/// anything else in it falls back to proper Unicode comparison, which is
/// slower and correct; typing "é" must find "Café".
private struct SearchNeedle {
    private let bytes: [UInt8]
    private let text: String
    private let isASCII: Bool
    /// Boyer–Moore–Horspool: for each byte, how far the window may jump when
    /// that byte turns up where the needle's last byte should be.
    ///
    /// A search over a million names was 10.7 ms of a 14.6 ms query, and
    /// nearly all of it was trying the needle at every offset of every name.
    /// One byte at the end of the window usually says the whole window is
    /// hopeless — "file-4242" cannot be anywhere near a `.dat`, because
    /// neither `d`, `a` nor `t` is in it — so the common case became one
    /// comparison a name instead of fifteen.
    private let skip: [UInt8]

    init(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        text = trimmed.lowercased()
        isASCII = trimmed.allSatisfy(\.isASCII)
        let needle = Array(text.utf8)
        bytes = needle

        // Clamped at 255 because the table is bytes. A jump shorter than it
        // could be is slower and never wrong; a jump longer would be.
        var table = [UInt8](repeating: UInt8(min(needle.count, 255)), count: 256)
        if needle.count > 1 {
            for position in 0..<(needle.count - 1) {
                table[Int(needle[position])] = UInt8(min(needle.count - 1 - position, 255))
            }
        }
        skip = table
    }

    /// Runs `body` with the needle and its skip table bound.
    ///
    /// Same reason the columns are bound: reaching into two arrays a million
    /// times to read the same unchanged bytes is most of what a search would
    /// otherwise do.
    func bound<R>(_ body: (Bound) -> R) -> R {
        bytes.withUnsafeBufferPointer { needle in
            skip.withUnsafeBufferPointer { table in
                body(Bound(needle: needle, skip: table, text: text, isASCII: isASCII))
            }
        }
    }

    /// A needle bound for the length of one search.
    struct Bound {
        let needle: UnsafeBufferPointer<UInt8>
        let skip: UnsafeBufferPointer<UInt8>
        let text: String
        let isASCII: Bool

        var isEmpty: Bool { needle.isEmpty }

        /// `inventory` is only for the path a non-ASCII needle takes, which
        /// has to build a `String` and fold it properly. The byte path, which
        /// is every search anybody actually types, never touches it.
        func matches(_ node: Int, in columns: InventoryColumns, _ inventory: Inventory) -> Bool {
            guard isASCII else { return inventory.name(of: node).lowercased().contains(text) }
            let length = Int(columns.nameLength[node])
            let wanted = needle.count
            guard length >= wanted, let base = columns.nameBytes.baseAddress else { return false }
            let name = base + Int(columns.nameOffset[node])

            let last = wanted - 1
            var offset = 0
            while offset + wanted <= length {
                let tail = Self.folded(name[offset + last])
                if tail == needle[last] {
                    var index = 0
                    while index < wanted, Self.folded(name[offset + index]) == needle[index] {
                        index += 1
                    }
                    if index == wanted { return true }
                }
                offset += Int(skip[Int(tail)])
            }
            return false
        }

        private static func folded(_ byte: UInt8) -> UInt8 {
            byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z") ? byte | 0x20 : byte
        }
    }
}

// MARK: - Browsing

public extension InventoryQuery {

    /// One folder's contents: what is directly inside it, in size order, with
    /// folders carrying the total of everything below them.
    ///
    /// This is the other half of the app. `run` searches a whole scope and
    /// answers "where are the big old files"; this answers "what is in here",
    /// which is the question someone actually asks when they are trying to
    /// understand a disk rather than sweep it. Both read the same index and
    /// neither touches the filesystem.
    ///
    /// A package is a leaf. It is a directory, and it is listed with its size,
    /// but nothing descends into it — offering someone the inside of a photo
    /// library is how a photo library gets destroyed.
    static func browse(
        _ folder: Int32,
        in inventory: Inventory,
        children: ChildIndex,
        query: FileQuery,
        limit: Int = 1000
    ) -> QueryResults {
        guard !inventory.isEmpty, folder >= 0, Int(folder) < inventory.count else { return .none }
        let started = DispatchTime.now()

        var matched: [Int32] = []
        var allocated: Int64 = 0
        var logical: Int64 = 0
        var belowFloor = 0
        let needle = SearchNeedle(query.searchText)
        let floor = query.visibilityFloor

        needle.bound { needle in
        inventory.withColumns { columns in
            for child in children.children(of: folder) {
                let node = Int(child)
                let flags = Inventory.Flags(rawValue: columns.flags[node])
                if flags.contains(.removed) { continue }
                if flags.contains(.hidden), !query.includeHidden { continue }
                if !needle.isEmpty, !needle.matches(node, in: columns, inventory) { continue }
                // A folder is measured by what is inside it, so a folder full
                // of small files is only hidden when the folder itself is
                // small.
                if columns.allocatedSize[node] < floor {
                    belowFloor += 1
                    continue
                }
                matched.append(child)
                allocated += columns.allocatedSize[node]
                logical += columns.logicalSize[node]
            }
        }
        }

        // Sorted whole rather than through the bounded heap `run` uses: a
        // folder's contents are what they are, and the count is the branching
        // factor of someone's disk, not the size of it.
        let ascending = query.sort == .oldestFirst
        matched.sort { left, right in
            let leftNode = Int(left), rightNode = Int(right)
            if ascending {
                let leftDate = inventory.modified[leftNode], rightDate = inventory.modified[rightNode]
                // An unknown date is not the oldest date; it goes last.
                if leftDate == Inventory.unknownDate { return false }
                if rightDate == Inventory.unknownDate { return true }
                return leftDate < rightDate
            }
            return inventory.allocatedSize[leftNode] > inventory.allocatedSize[rightNode]
        }

        let shown = Array(matched.prefix(limit))
        let elapsed = DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds
        return QueryResults(
            nodes: shown,
            matchCount: matched.count,
            matchedLogical: logical,
            matchedAllocated: allocated,
            hasMore: matched.count > shown.count,
            hiddenBelowFloor: belowFloor,
            duration: Double(elapsed) / 1e9
        )
    }

    /// Whether opening this row should go into it. A package is shown as one
    /// item and never entered.
    static func isNavigable(_ node: Int32, in inventory: Inventory) -> Bool {
        let flags = inventory.flags(of: Int(node))
        return flags.contains(.directory)
            && !flags.contains(.package)
            && !flags.contains(.removed)
            && !flags.contains(.unreadable)
    }

    /// The trail from the scanned root down to `node`, root first, for
    /// breadcrumbs.
    static func trail(to node: Int32, in inventory: Inventory) -> [Int32] {
        guard node > 0, Int(node) < inventory.count else { return [0] }
        var trail: [Int32] = []
        var current = Int(node)
        while current > 0 {
            trail.append(Int32(current))
            current = Int(inventory.parent[current])
        }
        trail.append(0)
        return trail.reversed()
    }
}
