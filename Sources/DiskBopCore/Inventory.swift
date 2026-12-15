//
//  Inventory.swift
//  DiskBopCore
//

import Foundation

/// The file inventory for one scanned scope, stored as parallel arrays rather
/// than an array of records.
///
/// Every filter DiskBop offers reads two or three fields — a date, a size, a
/// kind — across every entry. Laid out as records, a filter drags 60 bytes
/// through the cache to look at 12; laid out as columns it reads exactly the
/// columns it needs, which is what keeps a one-million-entry filter inside a
/// frame. Names live in one packed UTF-8 blob for the same reason: a million
/// `String`s cost more to allocate during a scan than the scan does.
public struct Inventory: Sendable, CustomStringConvertible {

    /// What an index is, in one line.
    ///
    /// Without this, any failed expectation that mentions an inventory prints
    /// every column of it — several thousand numbers for a fixture, and
    /// megabytes for anything real — which buries the one value the assertion
    /// was about. Swift Testing captures the whole expression, so the cheapest
    /// way to keep a failure readable is for the big thing in it to describe
    /// itself briefly.
    public var description: String {
        let covered = isCompletelyCovered ? "" : ", \(unreadable.count) unreadable"
        return "Inventory(\(root.lastPathComponent): \(count) entries, "
            + "\(removedCount) removed\(covered))"
    }

    public struct Flags: OptionSet, Sendable {
        public let rawValue: UInt16
        public init(rawValue: UInt16) { self.rawValue = rawValue }

        public static let directory = Self(rawValue: 1 << 0)
        public static let symbolicLink = Self(rawValue: 1 << 1)
        /// A directory macOS shows as one item: an app, a photo library.
        public static let package = Self(rawValue: 1 << 2)
        /// Inside a package. Counted towards its size, never offered on its own.
        public static let insidePackage = Self(rawValue: 1 << 3)
        /// Only in iCloud: the logical size is real, the storage is not.
        public static let dataless = Self(rawValue: 1 << 4)
        /// More than one name points at these bytes, so counting every name
        /// would count the storage more than once.
        public static let hardLinked = Self(rawValue: 1 << 5)
        /// A second or later name for bytes already counted elsewhere in this
        /// scope. Its allocated size is deliberately zero.
        public static let duplicateLink = Self(rawValue: 1 << 6)
        /// This directory could not be read, so its subtree is missing.
        public static let unreadable = Self(rawValue: 1 << 7)
        /// Something below here could not be read, so the total is a floor.
        public static let incompleteSubtree = Self(rawValue: 1 << 8)
        public static let hidden = Self(rawValue: 1 << 9)
        /// Gone since the last read. Kept as a tombstone so every other node
        /// index stays valid, and skipped by everything that reads the index.
        public static let removed = Self(rawValue: 1 << 10)
        /// A copy of another file's bytes: what Finder's Duplicate makes,
        /// until one of the two is edited. Trashing it frees nothing while
        /// the other one is still there, which is worth saying out loud
        /// rather than quietly counting the same bytes twice.
        ///
        /// The file it was copied from does not carry this — it owns its
        /// bytes — and is found through `sharingStorage(with:)`.
        public static let sharesStorage = Self(rawValue: 1 << 11)
        /// Set on the root when a walk stopped at `maximumEntries` rather than
        /// at the end of the disk.
        ///
        /// Its own bit rather than `incompleteSubtree`, because the two are
        /// cleared by different things: a folder that becomes readable again
        /// takes its trail of `incompleteSubtree` with it, and the fact that
        /// the walk never finished is not undone by that.
        public static let stoppedEarly = Self(rawValue: 1 << 12)
        /// For recursive searches. A visible child of a hidden directory
        /// remains browsable when that folder is explicitly chosen.
        public static let insideHidden = Self(rawValue: 1 << 13)
        static let hiddenTree: Self = [.hidden, .insideHidden]
    }

    /// Seconds since 2001, the same epoch as `Date.timeIntervalSinceReferenceDate`,
    /// which keeps a modification date in four bytes instead of eight and still
    /// spans 1933 to 2069. `unknownDate` is its own value, because a file whose
    /// date could not be read must never satisfy "older than" by accident.
    public static let unknownDate = Int32.min

    /// Unix seconds as the filesystem reports them, folded into the four-byte
    /// column. Dates outside 1933 to 2069 are clamped rather than wrapped: a
    /// wrapped date would put a file in the wrong side of an age filter, which
    /// is exactly the mistake this app must not make.
    public static func referenceSeconds(fromUnix seconds: Int64) -> Int32 {
        let shifted = seconds - 978_307_200
        if shifted <= Int64(Int32.min) + 1 { return Int32.min + 1 }
        if shifted >= Int64(Int32.max) { return Int32.max }
        return Int32(shifted)
    }

    public internal(set) var nameBytes: ContiguousArray<UInt8>
    public internal(set) var nameOffset: ContiguousArray<UInt32>
    public internal(set) var nameLength: ContiguousArray<UInt16>
    public internal(set) var parent: ContiguousArray<Int32>
    public internal(set) var fileID: ContiguousArray<UInt64>
    /// Bytes of data. For a directory, the total below it once rolled up.
    public internal(set) var logicalSize: ContiguousArray<Int64>
    /// Bytes of storage. For a directory, the total below it once rolled up.
    public internal(set) var allocatedSize: ContiguousArray<Int64>
    public internal(set) var modified: ContiguousArray<Int32>
    public internal(set) var flags: ContiguousArray<UInt16>
    public internal(set) var kind: ContiguousArray<UInt8>
    /// Entries below a directory, once rolled up. Zero for a file.
    public internal(set) var descendants: ContiguousArray<Int32>

    /// Where the scope this inventory covers begins, and what was authorised.
    public let root: URL
    public let deviceID: Int32
    /// Directories that could not be read, with the reason, so coverage can be
    /// described instead of silently understated.
    public internal(set) var unreadable: [UnreadableDirectory]
    /// File id to the identity of the bytes behind it, for the copies that
    /// share their storage with another name.
    ///
    /// Only copies are in here: a file that owns its bytes is found through
    /// them, by being the file they point at.
    ///
    /// Kept apart from the columns because almost nothing is a clone: a
    /// twelfth column of eight bytes an entry would cost eight megabytes a
    /// million files to say "no" a million times.
    public internal(set) var cloneIDs: [UInt64: UInt64] = [:]

    public var count: Int { parent.count }
    /// Includes the chosen root. Removed entries still have node numbers
    /// until compaction, but they no longer count against the scan limit.
    public var liveCount: Int { count - removedCount }
    public var isEmpty: Bool { parent.isEmpty }

    public struct UnreadableDirectory: Sendable, Equatable {
        public let node: Int32
        public let errorCode: Int32
        public var reason: String { String(cString: strerror(errorCode)) }
    }

    /// Which numbering of which tree this is.
    ///
    /// Anything that remembers a node number carries this with it, because the
    /// entry count cannot tell two states of an index apart: two scans of a
    /// tree nobody touched share it while numbering differently, since batches
    /// arrive in whatever order the workers finish.
    ///
    /// Set when an index is *built* — a scan, a decode, a compaction — and not
    /// when one is appended to, because a refresh patches the map alongside
    /// the appends and that map is still good. Random rather than counted so
    /// it needs no shared state between processes or threads.
    public let generation: UInt64 = .random(in: 1...UInt64.max)

    /// Unlike node numbering, contents can change even on an in-place refresh
    /// that neither adds nor removes entries. In-memory derived results bind to
    /// this value. Never persist it in a snapshot.
    var eventCursor: EventCursor?
    public internal(set) var revision: UInt64 = .random(in: 1...UInt64.max)

    init(
        storage: InventoryStorage,
        root: URL,
        deviceID: Int32,
        unreadable: [UnreadableDirectory]
    ) {
        self.nameBytes = storage.nameBytes
        self.nameOffset = storage.nameOffset
        self.nameLength = storage.nameLength
        self.parent = storage.parent
        self.fileID = storage.fileID
        self.logicalSize = storage.logicalSize
        self.allocatedSize = storage.allocatedSize
        self.modified = storage.modified
        self.flags = storage.flags
        self.kind = storage.kind
        self.descendants = storage.descendants
        self.root = root
        self.deviceID = deviceID
        self.unreadable = unreadable
        self.cloneIDs = storage.cloneIDs
    }

    /// An index, out of the storage a scan filled, with what stopped the scan
    /// recorded on it.
    ///
    /// Both engines end here so neither can forget: a walk that stopped at
    /// `maximumEntries` covers part of a disk, and an index that does not say
    /// so presents the part as the whole.
    static func finished(
        _ storage: InventoryStorage,
        root: URL,
        deviceID: Int32,
        stoppedEarly: Bool
    ) -> Self {
        var inventory = storage.finish(root: root, deviceID: deviceID)
        if stoppedEarly, !inventory.isEmpty {
            inventory.flags[0] |= Flags.stoppedEarly.rawValue
        }
        return inventory
    }

    public static func empty(root: URL, deviceID: Int32 = 0) -> Self {
        Self(storage: InventoryStorage(), root: root, deviceID: deviceID, unreadable: [])
    }

    // MARK: - Reading entries

    public func flags(of node: Int) -> Flags { Flags(rawValue: flags[node]) }
    public func isDirectory(_ node: Int) -> Bool { flags(of: node).contains(.directory) }
    public func fileKind(of node: Int) -> FileKind { FileKind(rawValue: kind[node]) ?? .other }

    public func name(of node: Int) -> String {
        nameBytes.text(at: Int(nameOffset[node]), length: Int(nameLength[node]))
    }

    /// `nil` for a date the filesystem did not report. Kept distinct from a
    /// very old date throughout: "unknown" is not "ancient".
    public func modifiedDate(of node: Int) -> Date? {
        let seconds = modified[node]
        guard seconds != Self.unknownDate else { return nil }
        return Date(timeIntervalSinceReferenceDate: TimeInterval(seconds))
    }

    /// Rebuilt by walking up the tree, because storing a path per entry would
    /// cost more than every other column together.
    ///
    /// Every component is appended as if it were a file, on purpose.
    /// `appendPathComponent` otherwise consults the filesystem and puts a
    /// trailing slash on anything that happens to be a directory — and a path
    /// that sometimes ends in a slash breaks every prefix comparison built on
    /// it: a folder stops containing its own contents, and the path a change
    /// notification names stops matching the node it belongs to.
    public func url(of node: Int) -> URL {
        var components: [String] = []
        var current = node
        while current > 0 {
            components.append(name(of: current))
            current = Int(parent[current])
        }
        var url = root
        for component in components.reversed() {
            url.append(path: component, directoryHint: .notDirectory)
        }
        return url
    }

    /// "Shares its storage with IMG_1234 copy.MOV. Moving one of them to the
    /// Trash frees nothing until both are gone."
    public func sharedStoragePhrase(for node: Int) -> String? {
        let others = sharingStorage(with: node)
        guard let first = others.first else { return nil }
        let names = others.count == 1
            ? name(of: Int(first))
            : "\(name(of: Int(first))) and \(others.count - 1) other"
                + (others.count == 2 ? "" : "s")
        return "Shares its storage with \(names). Moving one of them to the Trash frees "
            + "nothing until \(others.count == 1 ? "both" : "all of them") are gone."
    }

    /// The other names for one file's bytes, within this index.
    ///
    /// Empty for almost everything. When it is not, moving one of them to the
    /// Trash frees nothing until the last one goes, and the details panel says
    /// so rather than leaving somebody to wonder why the disk did not change.
    ///
    /// The count is of the copies in this index rather than of every one
    /// on the disk, because that is the number a person can do something
    /// about — and because asking the filesystem for the true count costs
    /// nearly half the scan, measured.
    public func sharingStorage(with node: Int) -> [Int32] {
        guard !cloneIDs.isEmpty else { return [] }
        // The identity of the bytes: a copy points at the file it came from,
        // and that file points at itself.
        let identity = cloneIDs[fileID[node]] ?? fileID[node]
        var found: [Int32] = []
        for other in 0..<count where other != node {
            guard !flags(of: other).contains(.removed), !isDirectory(other) else { continue }
            let theirs = cloneIDs[fileID[other]] ?? fileID[other]
            guard theirs == identity else { continue }
            found.append(Int32(other))
        }
        return found
    }

    /// True when something else in this index shares this entry's bytes.
    public func sharesStorage(_ node: Int) -> Bool {
        guard !cloneIDs.isEmpty else { return false }
        return !sharingStorage(with: node).isEmpty
    }

    /// Whether an entry is called this, without building its name.
    ///
    /// Resolving a path walks a folder's children comparing names; doing that
    /// through `name(of:)` allocates a String per child and throws it away.
    public func nameMatches(_ node: Int, _ utf8: some Collection<UInt8>) -> Bool {
        let length = Int(nameLength[node])
        guard length == utf8.count else { return false }
        let start = Int(nameOffset[node])
        var index = start
        for byte in utf8 {
            if nameBytes[index] != byte { return false }
            index += 1
        }
        return true
    }

    /// The scanned root, spelled the same way every path below it is.
    public var rootPath: String { Self.normalized(root) }

    /// One spelling per location: no trailing slash, ever, except for "/".
    static func normalized(_ url: URL) -> String {
        let path = url.path(percentEncoded: false)
        guard path.count > 1, path.hasSuffix("/") else { return path }
        return String(path.dropLast())
    }

    /// The nearest ancestor macOS treats as one item, or the node itself.
    /// Review operates on these, never on a file inside an app bundle.
    public func reviewableNode(for node: Int) -> Int {
        var current = node
        var result = node
        while current > 0 {
            if flags(of: current).contains(.package) { result = current }
            current = Int(parent[current])
        }
        return result
    }

    /// What the index itself costs, counted from the columns rather than read
    /// from the process, so the figure is the same on a busy Mac as on an idle
    /// one. Resident memory is reported beside it and includes the file cache,
    /// which is the system's to manage and not ours to claim.
    public var memoryFootprint: Int {
        nameBytes.count
            + nameOffset.count * MemoryLayout<UInt32>.stride
            + nameLength.count * MemoryLayout<UInt16>.stride
            + parent.count * MemoryLayout<Int32>.stride
            + fileID.count * MemoryLayout<UInt64>.stride
            + logicalSize.count * MemoryLayout<Int64>.stride
            + allocatedSize.count * MemoryLayout<Int64>.stride
            + modified.count * MemoryLayout<Int32>.stride
            + flags.count * MemoryLayout<UInt16>.stride
            + kind.count * MemoryLayout<UInt8>.stride
            + descendants.count * MemoryLayout<Int32>.stride
    }

    // MARK: - Changing

    /// Appends one entry. New nodes go on the end, which keeps the rule every
    /// other part of the index relies on: a child is always numbered after its
    /// parent.
    mutating func appendNode(
        name: String,
        parent owner: Int32,
        entry: ScannedEntry,
        flags entryFlags: Flags
    ) -> Int {
        let bytes = Array(name.utf8)
        nameOffset.append(UInt32(nameBytes.count))
        nameLength.append(UInt16(min(bytes.count, Int(UInt16.max))))
        nameBytes.append(contentsOf: bytes)
        parent.append(owner)
        fileID.append(entry.fileID)
        logicalSize.append(entry.logicalSize)
        allocatedSize.append(entry.allocatedSize)
        modified.append(entry.modified)
        flags.append(entryFlags.rawValue)
        kind.append(entry.kind)
        descendants.append(0)
        if entry.cloneID != 0 { cloneIDs[entry.fileID] = entry.cloneID }
        return parent.count - 1
    }

    /// Splices a freshly scanned subtree in under `owner`, renumbering it.
    /// Returns how many nodes were added.
    mutating func graft(_ subtree: Self, under owner: Int32, insidePackage: Bool) -> Int {
        guard subtree.count > 1 else { return 0 }
        // Where the subtree's node 1 lands. Everything below it keeps its
        // relative shape, so one subtraction renumbers the whole branch.
        let base = Int32(count)
        let nameBase = UInt32(nameBytes.count)
        nameBytes.append(contentsOf: subtree.nameBytes)
        var inherited = insidePackage ? Flags.insidePackage.rawValue : 0
        if !flags(of: Int(owner)).isDisjoint(with: .hiddenTree) { inherited |= Flags.insideHidden.rawValue }

        cloneIDs.merge(subtree.cloneIDs) { _, new in new }
        for node in 1..<subtree.count {
            nameOffset.append(nameBase + subtree.nameOffset[node])
            nameLength.append(subtree.nameLength[node])
            let subtreeParent = subtree.parent[node]
            parent.append(subtreeParent == 0 ? owner : base + subtreeParent - 1)
            fileID.append(subtree.fileID[node])
            logicalSize.append(subtree.logicalSize[node])
            allocatedSize.append(subtree.allocatedSize[node])
            modified.append(subtree.modified[node])
            flags.append(subtree.flags[node] | inherited)
            kind.append(subtree.kind[node])
            descendants.append(subtree.descendants[node])
        }
        return subtree.count - 1
    }

    /// Carries a grafted subtree's unreadable directories across, renumbered,
    /// and marks the branch above them as incompletely covered — the same two
    /// things a full scan's rollup does.
    mutating func adoptHoles(from subtree: Self, graftedAt owner: Int32) {
        guard !subtree.unreadable.isEmpty else { return }
        // The subtree's node 1 landed where the graft began, less the one node
        // it does not contribute (its own root).
        let base = count - (subtree.count - 1)
        for hole in subtree.unreadable {
            let moved = hole.node == 0 ? Int(owner) : base + Int(hole.node) - 1
            guard moved > 0, moved < count else { continue }
            markUnreadable(moved, errorCode: hole.errorCode)
        }
    }

    mutating func markRemoved(_ node: Int) {
        guard !flags(of: node).contains(.removed) else { return }
        flags[node] |= Flags.removed.rawValue
        removedCount += 1
    }

    /// Tombstones waiting to be compacted away.
    public internal(set) var removedCount = 0

    /// Worth renumbering once a quarter of the index is holes, and not before:
    /// compaction invalidates every node index the app is holding.
    public var wantsCompaction: Bool { removedCount > 4096 && removedCount * 4 > count }

    /// Drops the tombstones and renumbers what is left.
    public func compacted() -> Self {
        var result = Self.empty(root: root, deviceID: deviceID)
        result.eventCursor = eventCursor
        result.reserve(count - removedCount)
        var mapping = ContiguousArray<Int32>(repeating: -1, count: count)

        for node in 0..<count where !flags(of: node).contains(.removed) {
            let owner: Int32 = node == 0 ? -1 : mapping[Int(parent[node])]
            // A survivor under a removed parent cannot happen — removal marks
            // whole subtrees — but if it ever did, dropping it is better than
            // producing a node that points at nothing.
            guard node == 0 || owner >= 0 else { continue }
            mapping[node] = Int32(result.count)
            result.nameOffset.append(UInt32(result.nameBytes.count))
            result.nameLength.append(nameLength[node])
            let start = Int(nameOffset[node])
            result.nameBytes.append(contentsOf: nameBytes[start..<(start + Int(nameLength[node]))])
            result.parent.append(owner)
            result.fileID.append(fileID[node])
            result.logicalSize.append(logicalSize[node])
            result.allocatedSize.append(allocatedSize[node])
            result.modified.append(modified[node])
            result.flags.append(flags[node])
            result.kind.append(kind[node])
            result.descendants.append(descendants[node])
        }
        result.unreadable = unreadable.compactMap { hole in
            let moved = mapping[Int(hole.node)]
            return moved >= 0 ? UnreadableDirectory(node: moved, errorCode: hole.errorCode) : nil
        }
        // Keyed by file id, so compaction cannot invalidate it — but the rows
        // of files that are gone are dropped with them.
        //
        // Only when there is a table to filter. Almost no disk has clones at
        // all, and building a set of every file id on a million-entry index to
        // filter an empty dictionary is eight megabytes and a hash of every
        // entry, for nothing.
        if !cloneIDs.isEmpty {
            let surviving = Set(result.fileID)
            result.cloneIDs = cloneIDs.filter { surviving.contains($0.key) }
        }
        return result
    }

    private mutating func reserve(_ entries: Int) {
        nameBytes.reserveCapacity(entries * 24)
        nameOffset.reserveCapacity(entries)
        nameLength.reserveCapacity(entries)
        parent.reserveCapacity(entries)
        fileID.reserveCapacity(entries)
        logicalSize.reserveCapacity(entries)
        allocatedSize.reserveCapacity(entries)
        modified.reserveCapacity(entries)
        flags.reserveCapacity(entries)
        kind.reserveCapacity(entries)
        descendants.reserveCapacity(entries)
    }

    // MARK: - Totals

    /// Storage taken by everything in this scope, with additional names for
    /// already-counted bytes left out. Still not a figure to promise back:
    /// clones, snapshots and a shared APFS container all sit outside it.
    public var totalAllocated: Int64 { isEmpty ? 0 : allocatedSize[0] }
    public var totalLogical: Int64 { isEmpty ? 0 : logicalSize[0] }
    /// True when the walk stopped at `maximumEntries` rather than at the end
    /// of the disk.
    ///
    /// Every folder total in an index like this is a floor: the tree ends
    /// where the walk did, so anything presenting one as an answer must say
    /// so. The flag is on the root and in the flags column, so it survives
    /// being saved and read back.
    public var stoppedEarly: Bool {
        !isEmpty && flags(of: 0).contains(.stoppedEarly)
    }

    /// Whether everything in scope was actually looked at: nothing refused,
    /// and nothing left unvisited because the walk ran out of room.
    public var isCompletelyCovered: Bool {
        guard unreadable.isEmpty else { return false }
        guard !isEmpty else { return true }
        return !stoppedEarly && !flags(of: 0).contains(.incompleteSubtree)
    }
}

// A binding several columns deep closes on one line. Indenting each one
// would push the loop inside past the line limit, to say nothing of what it
// would do to read: the nesting carries no meaning, it is one
// `withUnsafeBufferPointer` per column and nothing else.
// swiftlint:disable closure_end_indentation
/// An index's columns, bound for the length of one pass over them.
///
/// Every hot loop in DiskBop learned the same lesson separately: reaching a
/// column through `Inventory` per node is a trip through a struct to a buffer
/// that has not moved, and at a million entries those trips are most of the
/// work. This is that binding, once, for anything that wants to read across
/// several columns at speed.
///
/// The pointers live only for the call to `withColumns`. Nothing may keep one.
public struct InventoryColumns {
    public let count: Int
    public let nameBytes: UnsafeBufferPointer<UInt8>
    public let nameOffset: UnsafeBufferPointer<UInt32>
    public let nameLength: UnsafeBufferPointer<UInt16>
    public let parent: UnsafeBufferPointer<Int32>
    public let logicalSize: UnsafeBufferPointer<Int64>
    public let allocatedSize: UnsafeBufferPointer<Int64>
    public let modified: UnsafeBufferPointer<Int32>
    public let flags: UnsafeBufferPointer<UInt16>
    public let kind: UnsafeBufferPointer<UInt8>
}

public extension Inventory {

    /// Runs `body` with every column bound. The pointers are valid for the
    /// duration of the call and not one instruction longer.
    func withColumns<R>(_ body: (InventoryColumns) -> R) -> R {
        nameBytes.withUnsafeBufferPointer { nameBytes in
        nameOffset.withUnsafeBufferPointer { nameOffset in
        nameLength.withUnsafeBufferPointer { nameLength in
        parent.withUnsafeBufferPointer { parent in
        logicalSize.withUnsafeBufferPointer { logicalSize in
        allocatedSize.withUnsafeBufferPointer { allocatedSize in
        modified.withUnsafeBufferPointer { modified in
        flags.withUnsafeBufferPointer { flags in
        kind.withUnsafeBufferPointer { kind in
            body(InventoryColumns(
                count: count,
                nameBytes: nameBytes,
                nameOffset: nameOffset,
                nameLength: nameLength,
                parent: parent,
                logicalSize: logicalSize,
                allocatedSize: allocatedSize,
                modified: modified,
                flags: flags,
                kind: kind
            ))
        }}}}}}}}}
    }
}
// swiftlint:enable closure_end_indentation

extension Inventory {
    /// Reconstruct the path once from the packed component names. Creating
    /// and re-encoding a URL per ancestor dominates large candidate lists.
    public func path(of node: Int) -> String {
        let root = rootPath
        if node <= 0 { return root }
        var size = root == "/" ? 0 : root.utf8.count
        let prefix = size
        var position = node
        while position > 0 {
            size += Int(nameLength[position]) + 1
            position = Int(parent[position])
        }
        return String(unsafeUninitializedCapacity: size) { bytes in
            if prefix > 0 { _ = bytes.initialize(from: root.utf8) }
            var end = size
            var current = node
            while current > 0 {
                let start = Int(nameOffset[current])
                let count = Int(nameLength[current])
                end -= count
                _ = bytes[end..<(end + count)].initialize(from: nameBytes[start..<(start + count)])
                end -= 1
                bytes[end] = UInt8(ascii: "/")
                current = Int(parent[current])
            }
            return size
        }
    }
}
