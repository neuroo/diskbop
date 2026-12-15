//
//  InventoryQuery.swift
//  DiskBopCore
//

import Foundation

/// Runs a `FileQuery` over an `Inventory`.
///
/// One pass over the columns the filter actually reads, holding only the best
/// `limit` results in a bounded buffer rather than sorting everything that matched.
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
        disk: VolumeIdentity? = nil,
        children: ChildIndex? = nil,
        after: Int32? = nil
    ) -> QueryResults {
        part(
            query,
            on: inventory,
            limit: limit,
            now: now,
            calendar: calendar,
            twins: twins,
            disk: disk,
            children: children,
            after: after,
            range: nil
        )
    }

    static func part(
        _ query: FileQuery,
        on inventory: Inventory,
        limit: Int = 500,
        now: Date = Date(),
        calendar: Calendar = .current,
        twins: Twins.Index? = nil,
        disk: VolumeIdentity? = nil,
        children: ChildIndex? = nil,
        after: Int32? = nil,
        range: Range<Int>? = nil
    ) -> QueryResults {
        guard isNavigable(query.scope, in: inventory) else { return .none }
        let started = DispatchTime.now()

        let predicate = InventoryPredicate(query, now: now, calendar: calendar)
        let scope = Int(query.scope)
        let needle = SearchNeedle(query.searchText)

        var page = TopEntries(limit: limit, sort: query.sort)
        page.start(after: after, in: inventory)
        var belowFloor = 0
        var matchCount = 0
        var matchedLogical: Int64 = 0
        var matchedAllocated: Int64 = 0

        needle.bound { needle in
            inventory.withColumns { columns in
                @inline(__always)
                func visit(_ node: Int, checkScope: Bool) {
                    guard predicate.accepts(node, in: columns) else { return }
                    if columns.allocatedSize[node] < query.minimumBytes { return }
                    // The name check before the scope walk: comparing a few bytes
                    // rejects most entries outright, where establishing that a node
                    // is inside a folder costs a walk up to the root.
                    if !needle.isEmpty, !needle.matches(node, in: columns, inventory) { return }
                    if checkScope, !isDescendant(node, of: scope, in: columns) { return }
                    // Last, because it is the most expensive question to ask and the
                    // cheap ones have already thrown most rows away.
                    if query.elsewhere != .any {
                        guard let twins, let disk,
                              twins.matches(query.elsewhere, node: node, in: inventory, on: disk) else {
                            return
                        }
                    }

                    let size = columns.allocatedSize[node]
                    if size < predicate.floor {
                        belowFloor += 1
                        return
                    }
                    matchCount += 1
                    matchedLogical += columns.logicalSize[node]
                    matchedAllocated += size
                    page.offer(node: Int32(node), size: size, modified: columns.modified[node])
                }

                // A scoped search follows the links already built for browsing.
                // A whole-disk query remains a linear scan of packed columns.
                if scope > 0, let children, children.accounts(for: inventory) {
                    walk(query.scope, in: columns, children: children) { visit($0, checkScope: false) }
                } else {
                    for node in range ?? (1..<columns.count) {
                        if node & 8191 == 0, Task.isCancelled { return }
                        visit(node, checkScope: scope > 0)
                    }
                }
            }
        }

        let shown = page.sorted()
        let elapsed = DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds
        return QueryResults(
            nodes: shown,
            matchCount: matchCount,
            matchedLogical: matchedLogical,
            matchedAllocated: matchedAllocated,
            hasMore: page.hasMore,
            hiddenBelowFloor: belowFloor,
            separateLeaves: 0,
            duration: Double(elapsed) / 1e9
        )
    }

    static func walk(
        _ scope: Int32, in columns: InventoryColumns, children: ChildIndex, visit: (Int) -> Void
    ) {
        var frontier = [scope]
        while let folder = frontier.popLast() {
            if Task.isCancelled { return }
            for child in children.children(of: folder) {
                let node = Int(child)
                if node & 8191 == 0, Task.isCancelled { return }
                let flags = Inventory.Flags(rawValue: columns.flags[node])
                if flags.contains(.directory), !flags.contains(.package) {
                    if !flags.contains(.removed) { frontier.append(child) }
                } else {
                    visit(node)
                }
            }
        }
    }

    /// Walking up is cheaper than marking a subtree, and a tree is shallow.
    private static func isDescendant(_ node: Int, of ancestor: Int, in columns: InventoryColumns) -> Bool {
        var current = node
        while current > 0 {
            if current == ancestor { return true }
            if columns.flags[current] & Inventory.Flags.removed.rawValue != 0 { return false }
            current = Int(columns.parent[current])
        }
        return ancestor == 0
    }
}

/// Everything the filter asks of one entry, resolved once so the loop does
/// arithmetic rather than interpretation.
struct InventoryPredicate {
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
        if !includeHidden, !flags.isDisjoint(with: .hiddenTree) { return false }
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

/// Case-insensitive substring search over the packed names.
///
/// The common case — an ASCII query — is matched against the raw bytes, so a
/// search does not build a million `String`s to throw them away. A query with
/// anything else in it falls back to proper Unicode comparison, which is
/// slower and correct; typing "é" must find "Café".
struct SearchNeedle {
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
        isASCII = text.utf8.allSatisfy { $0 < 128 }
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
            let length = Int(columns.nameLength[node])
            guard let base = columns.nameBytes.baseAddress else { return false }
            let name = base + Int(columns.nameOffset[node])
            if !isASCII {
                // A Unicode needle cannot match an all-ASCII lowercased name.
                // Keep the full Unicode comparison for every possible match.
                guard Self.hasNonASCII(name, length) else { return false }
                return inventory.name(of: node).lowercased().contains(text)
            }
            let wanted = needle.count
            guard length >= wanted else { return false }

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

        private static func hasNonASCII(_ bytes: UnsafePointer<UInt8>, _ count: Int) -> Bool {
            let buffer = UnsafeRawPointer(bytes)
            var position = 0
            while position + 8 <= count {
                let word = buffer.loadUnaligned(fromByteOffset: position, as: UInt64.self)
                if word & 0x8080_8080_8080_8080 != 0 { return true }
                position += 8
            }
            while position < count {
                if bytes[position] > 127 { return true }
                position += 1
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
        limit: Int = 1000,
        foldersOnly: Bool = false,
        after: Int32? = nil
    ) -> QueryResults {
        guard isNavigable(folder, in: inventory), children.accounts(for: inventory) else { return .none }
        let started = DispatchTime.now()

        var page = TopEntries(limit: limit, sort: query.sort)
        page.start(after: after, in: inventory)
        var matches = 0
        var leaves = 0
        var allocated: Int64 = 0
        var logical: Int64 = 0
        var belowFloor = 0
        let needle = SearchNeedle(query.searchText)
        let floor = query.visibilityFloor
        let limited = inventory.stoppedEarly

        needle.bound { needle in
        inventory.withColumns { columns in
            for child in children.children(of: folder) {
                let node = Int(child)
                if node & 8191 == 0, Task.isCancelled { break }
                // A map that does not belong to this index is refused before
                // it gets here, but the cost of being wrong about that once is
                // a read off the end of a column rather than a wrong list, so
                // it is checked here as well.
                guard node > 0, node < columns.count else { continue }
                let flags = Inventory.Flags(rawValue: columns.flags[node])
                if flags.contains(.removed) { continue }
                if flags.contains(.hidden), !query.includeHidden { continue }
                if !needle.isEmpty, !needle.matches(node, in: columns, inventory) { continue }
                // A folder is measured by what is inside it, so a folder full
                // of small files is only hidden when the folder itself is
                // small.
                if columns.allocatedSize[node] < query.minimumBytes { continue }
                // A skipped or unvisited folder has no reliable size.
                // Keep it reachable even under the default display floor.
                if columns.allocatedSize[node] < floor,
                   !flags.contains(.directory)
                    || (!limited && flags.isDisjoint(with: [.unreadable, .incompleteSubtree])) {
                    belowFloor += 1
                    continue
                }
                if foldersOnly && (!flags.contains(.directory) || flags.contains(.package)) {
                    leaves += 1
                    continue
                }
                matches += 1
                page.offer(node: child, size: columns.allocatedSize[node], modified: columns.modified[node])
                allocated += columns.allocatedSize[node]
                logical += columns.logicalSize[node]
            }
        }
        }

        let shown = page.sorted()
        let elapsed = DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds
        return QueryResults(
            nodes: shown,
            matchCount: matches,
            matchedLogical: logical,
            matchedAllocated: allocated,
            hasMore: page.hasMore,
            hiddenBelowFloor: belowFloor,
            separateLeaves: leaves,
            duration: Double(elapsed) / 1e9
        )
    }

    /// Whether opening this row should go into it. A package is shown as one
    /// item and never entered.
    static func isNavigable(_ node: Int32, in inventory: Inventory) -> Bool {
        guard node >= 0, Int(node) < inventory.count else { return false }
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
