//
//  Twins.swift
//  DiskBopCore
//

import Foundation

/// Files that look like the same file, somewhere else.
///
/// A twin is a metadata match and nothing more: the same name, the same
/// logical size and the same modification second. DiskBop never reads a byte
/// of a file, so it cannot and does not claim two files are identical — every
/// place a twin is shown says what was compared. A file that was renamed, or
/// saved again, is not a twin, and the absence of a twin is not evidence of
/// anything.
///
/// A package is compared as one item: its name, its rolled-up logical size and
/// the newest date inside it. Files inside packages are never matched on their
/// own, because a shared framework inside two apps is not a duplicate anybody
/// can act on.
public struct Twins: Sendable {

    /// A 64-bit mix of the three fields. Collisions are possible and harmless:
    /// this decides whether to *show* a hint, never whether to move anything.
    public static func fingerprint(of node: Int, in inventory: Inventory) -> UInt64? {
        let flags = inventory.flags(of: node)
        guard !flags.contains(.removed), !flags.contains(.symbolicLink),
              !flags.contains(.duplicateLink), !flags.contains(.insidePackage) else {
            return nil
        }
        if flags.contains(.directory), !flags.contains(.package) { return nil }

        let length = Int(inventory.nameLength[node])
        guard length > 0 else { return nil }
        return inventory.nameBytes.withUnsafeBufferPointer { bytes in
            guard let base = bytes.baseAddress else { return nil }
            return mix(
                name: base + Int(inventory.nameOffset[node]),
                length: length,
                size: inventory.logicalSize[node],
                modified: inventory.modified[node]
            )
        }
    }

    /// The hash itself, in one place.
    ///
    /// One node's fingerprint is looked up in a table built by the bulk pass,
    /// so the two must agree exactly — which means they must be the same code,
    /// not two copies of it. `TwinsTests.oneNodeMatchesTheBulkPass` holds it.
    ///
    /// Eight bytes at a time. A byte at a time is a multiply per byte and
    /// each one waits for the last: 18 million dependent multiplies over a
    /// million names, which was half the whole table. The finish is
    /// splitmix64's, because the low bits pick a slot in that table and the
    /// high bits are what verifies it — both halves have to be well mixed.
    static func mix(
        name: UnsafePointer<UInt8>,
        length: Int,
        size: Int64,
        modified: Int32
    ) -> UInt64 {
        let prime: UInt64 = 0x0000_0100_0000_01b3
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        var offset = 0
        while offset + 8 <= length {
            let word = UnsafeRawPointer(name + offset).loadUnaligned(as: UInt64.self)
            hash = (hash ^ word) &* prime
            offset += 8
        }
        var tail: UInt64 = 0
        while offset < length {
            tail = (tail &<< 8) | UInt64(name[offset])
            offset += 1
        }
        hash = (hash ^ tail) &* prime
        hash = (hash ^ UInt64(bitPattern: size)) &* prime
        hash = (hash ^ UInt64(UInt32(bitPattern: modified))) &* prime

        hash ^= hash &>> 33
        hash &*= 0xff51_afd7_ed55_8ccd
        hash ^= hash &>> 33
        return hash
    }

    /// Every entry's fingerprint in one pass, with `0` for the entries that
    /// do not have one.
    ///
    /// Zero is a legitimate hash and will, about once in eighteen quintillion,
    /// cost one file its twin hint. That is the right trade for not carrying
    /// a million optionals: nothing is decided by a fingerprint except whether
    /// to show a sentence.
    static func fingerprints(of inventory: Inventory) -> [UInt64] {
        var prints = [UInt64](repeating: 0, count: inventory.count)
        prints.withUnsafeMutableBufferPointer { out in
            forEachFingerprint(of: inventory) { node, print in out[node] = print }
        }
        return prints
    }

    /// Which entries get a fingerprint at all: files, and a package as itself.
    ///
    /// Separated from the hashing because a table has to know how big to be
    /// before it is filled, and flags alone answer that — one sequential read
    /// of one column, against hashing a million names twice.
    static func fingerprintableCount(in inventory: Inventory) -> Int {
        var wanted = 0
        inventory.flags.withUnsafeBufferPointer { flags in
            inventory.nameLength.withUnsafeBufferPointer { lengths in
                for node in 1..<flags.count where lengths[node] != 0 {
                    if isFingerprintable(flags[node]) { wanted += 1 }
                }
            }
        }
        return wanted
    }

    private static func isFingerprintable(_ flags: UInt16) -> Bool {
        let skip = Inventory.Flags.removed.rawValue | Inventory.Flags.symbolicLink.rawValue
            | Inventory.Flags.duplicateLink.rawValue | Inventory.Flags.insidePackage.rawValue
        if flags & skip != 0 { return false }
        // A folder is not a thing that is "the same file somewhere else"; a
        // package is, because that is how it is shown.
        if flags & Inventory.Flags.directory.rawValue != 0,
           flags & Inventory.Flags.package.rawValue == 0 { return false }
        return true
    }

    /// Every entry's fingerprint, one at a time, in node order.
    ///
    /// Comparisons stream the entries. The table builder uses the same pass
    /// to produce a dense column for its fill loop.
    static func forEachFingerprint(of inventory: Inventory, _ body: (Int, UInt64) -> Void) {
        let flagColumn = inventory.flags
        let offsetColumn = inventory.nameOffset
        let lengthColumn = inventory.nameLength
        let sizeColumn = inventory.logicalSize
        let dateColumn = inventory.modified

        inventory.nameBytes.withUnsafeBufferPointer { names in
            guard let base = names.baseAddress else { return }
            for node in 1..<inventory.count {
                guard isFingerprintable(flagColumn[node]) else { continue }
                let length = Int(lengthColumn[node])
                if length == 0 { continue }
                body(node, mix(
                    name: base + Int(offsetColumn[node]),
                    length: length,
                    size: sizeColumn[node],
                    modified: dateColumn[node]
                ))
            }
        }
    }

    /// Where one fingerprint was seen.
    public struct Sighting: Sendable, Equatable {
        public let disk: VolumeIdentity
        public let diskName: String
        public let node: Int32
        /// `nil` for a disk that is connected now.
        public let lastSeen: Date?

        public init(disk: VolumeIdentity, diskName: String, node: Int32, lastSeen: Date?) {
            self.disk = disk
            self.diskName = diskName
            self.node = node
            self.lastSeen = lastSeen
        }
    }

    /// One disk's fingerprints. Built off the main thread and kept in memory:
    /// it is never written into the index, so the snapshot format does not
    /// move.
    public struct Table: Sendable {
        public let disk: VolumeIdentity
        public let diskName: String
        public let lastSeen: Date?
        /// The first node carrying each fingerprint. Almost every fingerprint
        /// has exactly one, so this holds a node rather than a list of them —
        /// a list per entry was a million small allocations and ten times the
        /// cost of the whole table.
        private let firstNode: FingerprintTable
        /// The few fingerprints that turned up more than once, in full. A
        /// `Dictionary` is right here: on a real disk this holds hundreds of
        /// entries, not millions.
        private let repeats: [UInt64: [Int32]]

        public init(
            of inventory: Inventory,
            disk: VolumeIdentity,
            diskName: String,
            lastSeen: Date? = nil
        ) {
            self.disk = disk
            self.diskName = diskName
            self.lastSeen = lastSeen

            // Counted by flags alone first, so the table is made the right
            // size without hashing a million names twice.
            let prints = Twins.fingerprints(of: inventory)
            var first = FingerprintTable(sizedFor: Twins.fingerprintableCount(in: inventory))
            repeats = first.fill(from: prints)
            firstNode = first
        }

        /// A filter only needs existence. Even thousands of copies cost one lookup.
        fileprivate func contains(_ fingerprint: UInt64, excluding node: Int?) -> Bool {
            guard let first = firstNode.node(for: fingerprint) else { return false }
            return Int(first) != node || repeats[fingerprint] != nil
        }

        public func nodes(matching fingerprint: UInt64) -> [Int32] {
            if let many = repeats[fingerprint] { return many }
            guard let one = firstNode.node(for: fingerprint) else { return [] }
            return [one]
        }
    }

    /// Two disks, side by side: what only one has, what both have, and what
    /// only the other has.
    ///
    /// Matched by name, size and date — the same fingerprint the rest of this
    /// file uses, and never by contents. A file that was renamed or saved
    /// again counts as different, which the screen says in so many words.
    public struct Comparison: Sendable, Equatable {
        public struct Side: Sendable, Equatable {
            public let name: String
            public let bytes: Int64
            public let items: Int
        }

        public let left: Side
        public let right: Side
        public let shared: Side

        public init(left: Side, right: Side, shared: Side) {
            self.left = left
            self.right = right
            self.shared = shared
        }
    }

    /// Compares two indexes. Files only: a folder is not a thing that is
    /// "on both disks", it is a place where things are.
    public static func compare(
        _ left: Inventory,
        named leftName: String,
        with right: Inventory,
        named rightName: String
    ) -> Comparison {
        // A zero count marks a fingerprint as shared. Keep the key so every
        // subsequent copy on the left still counts, without a second hash set.
        var rightPrints: [UInt64: (bytes: Int64, items: Int)] = [:]
        rightPrints.reserveCapacity(fingerprintableCount(in: right))
        forEachFingerprint(of: right) { node, print in
            guard print != 0 else { return }
            let existing = rightPrints[print] ?? (0, 0)
            rightPrints[print] = (existing.bytes + right.allocatedSize[node], existing.items + 1)
        }
        var onlyLeft = (bytes: Int64(0), items: 0)
        var shared = (bytes: Int64(0), items: 0)
        forEachFingerprint(of: left) { node, print in
            guard print != 0 else { return }
            if let index = rightPrints.index(forKey: print) {
                shared.bytes += left.allocatedSize[node]
                shared.items += 1
                rightPrints.values[index] = (0, 0)
            } else {
                onlyLeft.bytes += left.allocatedSize[node]
                onlyLeft.items += 1
            }
        }

        var onlyRight = (bytes: Int64(0), items: 0)
        for side in rightPrints.values {
            onlyRight.bytes += side.bytes
            onlyRight.items += side.items
        }

        return Comparison(
            left: Comparison.Side(name: leftName, bytes: onlyLeft.bytes, items: onlyLeft.items),
            right: Comparison.Side(name: rightName, bytes: onlyRight.bytes, items: onlyRight.items),
            shared: Comparison.Side(name: "both", bytes: shared.bytes, items: shared.items)
        )
    }

    /// Every disk DiskBop has an index for, searched together.
    public struct Index: Sendable {
        private let tables: [Table]

        public init(tables: [Table]) {
            self.tables = tables
        }

        public var diskCount: Int { tables.count }

        public func hasOtherDisk(than disk: VolumeIdentity) -> Bool {
            tables.contains { $0.disk != disk }
        }

        /// Everywhere else this file appears. The file itself is excluded, and
        /// so is any other name for the same bytes on the same disk.
        public func sightings(
            of node: Int,
            in inventory: Inventory,
            on disk: VolumeIdentity
        ) -> [Sighting] {
            guard let print = Twins.fingerprint(of: node, in: inventory) else { return [] }
            var found: [Sighting] = []
            for table in tables {
                for other in table.nodes(matching: print) {
                    if table.disk == disk, Int(other) == node { continue }
                    found.append(Sighting(
                        disk: table.disk,
                        diskName: table.diskName,
                        node: other,
                        lastSeen: table.lastSeen
                    ))
                }
            }
            return found
        }

        public func hasTwin(_ node: Int, in inventory: Inventory, on disk: VolumeIdentity) -> Bool {
            guard let print = Twins.fingerprint(of: node, in: inventory) else { return false }
            return tables.contains { $0.contains(print, excluding: $0.disk == disk ? node : nil) }
        }

        /// Whether a row passes the Elsewhere filter.
        public func matches(
            _ rule: FileQuery.Elsewhere,
            node: Int,
            in inventory: Inventory,
            on disk: VolumeIdentity
        ) -> Bool {
            guard rule != .any else { return true }
            guard let print = Twins.fingerprint(of: node, in: inventory), print != 0 else { return false }
            for table in tables {
                let local = table.disk == disk
                if rule == .onAnotherDisk && local { continue }
                if rule == .onThisDisk && !local { continue }
                if table.contains(print, excluding: local ? node : nil) { return rule != .nowhereElse }
            }
            return rule == .nowhereElse
        }
    }

    /// How one match should be described, in words that say what was compared.
    /// `folder` names where a twin on the *same* disk lives, when the caller
    /// can work it out: "Also in Documents/Old on this disk" is an answer,
    /// and "somewhere on this disk" is a shrug.
    ///
    /// A copy on a disk that is not plugged in says so. `lastSeen` is set
    /// only for a disk that is away, and the old wording — "last seen 11 Sep"
    /// — left somebody to work out for themselves that DiskBop was describing
    /// a disk it could not see. Read quickly, beside a file about to be moved,
    /// that is the app appearing to vouch for a backup nobody has checked.
    public static func phrase(
        for sightings: [Sighting],
        on disk: VolumeIdentity,
        folder: String? = nil
    ) -> String? {
        guard !sightings.isEmpty else { return nil }
        let elsewhere = Set(sightings.map(\.disk).filter { $0 != disk })
        if elsewhere.count > 1 {
            return "Also on \(elsewhere.count) other disks, same name, size and date."
        }
        if let other = elsewhere.first, let sighting = sightings.first(where: { $0.disk == other }) {
            guard let seen = sighting.lastSeen else {
                return "Also on \(sighting.diskName), same name, size and date."
            }
            let when = seen.formatted(date: .abbreviated, time: .omitted)
            return "Also on \(sighting.diskName), which is not plugged in — "
                + "as it was on \(when), same name, size and date."
        }
        guard let folder else {
            return "Also elsewhere on this disk, same name, size and date."
        }
        return "Also in \(folder) on this disk, same name, size and date."
    }
}

/// Fingerprint to node, one slot to a cache line.
///
/// Open-addressed and indexed by the fingerprint's own low bits, because a
/// dictionary would hash a value that is already a hash. At most
/// two thirds of the slots are filled so linear probing stays cheap.
///
/// What it costs is memory rather than arithmetic: a million entries land in
/// random slots, and slot width decides how much of the table a probe drags
/// through the caches. Fingerprint and node share one slot so that is one
/// miss; splitting them across two arrays, or holding only the node and
/// checking it against the fingerprints, are each a second random read.
///
/// The whole fingerprint is kept rather than a tag of it. Truncating is
/// faster and would let two files be called the same file on a partial match,
/// and the sentence this produces is "also on your other disk", said to
/// somebody deciding what to delete.
///
/// Zero is the empty slot, which costs nothing: a fingerprint of zero already
/// means "this entry does not have one" everywhere else in this file, and is
/// never inserted.
struct FingerprintTable: Sendable {

    private struct Slot {
        var fingerprint: UInt64 = 0
        var node: Int32 = 0
    }

    private var slots: [Slot]
    private let mask: Int

    /// Sized from the entries that will actually go in rather than from the
    /// index — a disk of a million entries whose files are mostly inside
    /// packages has very few, and rounding up from the wrong number would be
    /// megabytes of empty table.
    init(sizedFor wanted: Int) {
        var capacity = 16
        while capacity < wanted + (wanted + 1) / 2 { capacity <<= 1 }
        slots = [Slot](repeating: Slot(), count: capacity)
        mask = capacity - 1
    }

    /// Fills the table from one pass's fingerprints, and hands back the few
    /// that turned up more than once.
    ///
    /// The whole fill is one function, and the table's storage is bound once
    /// for it, because the alternative — a public `insert` called a million
    /// times — reaches the buffer and re-checks its uniqueness on every one of
    /// them. Handing the loop a closure instead was measured too, and is worse
    /// again by half: a closure that mutates the table it is filling puts that
    /// table on the heap.
    mutating func fill(from prints: [UInt64]) -> [UInt64: [Int32]] {
        var repeats: [UInt64: [Int32]] = [:]
        let mask = self.mask
        slots.withUnsafeMutableBufferPointer { table in
            for node in 1..<prints.count {
                let fingerprint = prints[node]
                guard fingerprint != 0 else { continue }
                var at = Int(truncatingIfNeeded: fingerprint) & mask
                // Bounded even though the table has spare capacity:
                // the size comes from counting one column and the fill from
                // hashing another, and if those two ever disagreed this loop
                // would spin forever in front of somebody. Giving up costs at
                // worst one twin hint that is not shown; hanging costs them
                // the app.
                var probes = 0
                while table[at].fingerprint != 0, probes < table.count {
                    if table[at].fingerprint == fingerprint {
                        // Two files with the same name, size and date on one
                        // disk: rare, and the first one found stays first.
                        repeats[fingerprint, default: [table[at].node]].append(Int32(node))
                        break
                    }
                    at = (at &+ 1) & mask
                    probes += 1
                }
                if table[at].fingerprint == 0 {
                    table[at] = Slot(fingerprint: fingerprint, node: Int32(node))
                }
            }
        }
        return repeats
    }

    func node(for fingerprint: UInt64) -> Int32? {
        guard fingerprint != 0 else { return nil }
        var at = Int(truncatingIfNeeded: fingerprint) & mask
        var probes = 0
        while slots[at].fingerprint != 0, probes < slots.count {
            if slots[at].fingerprint == fingerprint { return slots[at].node }
            at = (at &+ 1) & mask
            probes += 1
        }
        return nil
    }
}
