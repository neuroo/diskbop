//
//  Strata.swift
//  DiskBopCore
//

import Foundation

/// How much of a disk was last changed in each year.
///
/// The anti-treemap. A treemap says *where* the bytes are; strata says *when*
/// they last mattered, which is the more useful question when someone is
/// deciding what they still need. It is one pass over one column.
///
/// Files only. A folder's date is the newest thing inside it, so counting
/// folders too would count the same bytes twice — and a package is one item
/// with one date, so it counts once, as itself.
public struct Strata: Sendable, Equatable {

    public struct Band: Sendable, Equatable, Identifiable {
        /// `nil` for the band of files whose date the filesystem never gave.
        public let year: Int?
        public let allocated: Int64
        public let items: Int

        public var id: Int { year ?? Int.min }
        public var label: String { year.map(String.init) ?? "Unknown date" }
    }

    /// Newest year first; the unknown band always last.
    public let bands: [Band]
    public let total: Int64
    /// Items with a size but no storage — only in iCloud — which contribute
    /// nothing here and are counted separately rather than silently dropped.
    public let cloudOnlyItems: Int
    /// True when a folder in scope could not be read, so every figure is a
    /// floor.
    public let isPartial: Bool

    public static let empty = Self(bands: [], total: 0, cloudOnlyItems: 0, isPartial: false)

    public static func of(
        _ inventory: Inventory,
        under scope: Int32 = 0,
        children: ChildIndex? = nil,
        calendar: Calendar = .current,
        includeHidden: Bool = true
    ) -> Self {
        of(
            inventory,
            under: scope,
            children: children,
            calendar: calendar,
            alwaysWalking: false,
            includeHidden: includeHidden
        )
    }

    /// The same thing, with the whole-disk shortcut refused.
    ///
    /// Nothing in the app calls this. It exists so `StrataTests` can put the
    /// linear pass and the walk side by side over one tree and require the
    /// same answer, which is the only thing making the shortcut safe: the two
    /// leave packages out by different means, and a package whose contents
    /// stopped carrying `insidePackage` would show up here and nowhere else.
    static func of(
        _ inventory: Inventory,
        under scope: Int32,
        children: ChildIndex?,
        calendar: Calendar,
        alwaysWalking: Bool,
        includeHidden: Bool = true
    ) -> Self {
        guard scope >= 0, Int(scope) < inventory.count, !Task.isCancelled,
              children?.accounts(for: inventory) != false else { return .empty }

        // A flat array rather than a dictionary: there are only ever a hundred
        // years, and hashing an integer a million times is not free.
        let span = YearTable.lastYear - YearTable.firstYear + 1
        // A scope with an unreadable folder under it, or a walk that simply
        // stopped — the second ends the tree wherever it got to, so every band
        // is a floor even though nothing was refused.
        let wasBlind = inventory.stoppedEarly
            || inventory.flags(of: Int(scope)).contains(.incompleteSubtree)

        // One table for the whole pass. Asking Foundation for the year of
        // every file was three hundred milliseconds of this, and it is the
        // same hundred and thirty boundaries every time.
        let years = YearTable(calendar: calendar)
        // The whole disk is the case the screen actually opens in, and for it
        // there is nothing to walk: every live node is visited exactly once
        // either way, and the columns are already in the order the machine
        // wants to read them. The walk stays for a scoped view, where the
        // question really is "what is under this folder".
        let scopeFlags = inventory.flags(of: Int(scope))
        let wholeDisk = scope == 0
            && !alwaysWalking
            && scopeFlags.contains(.directory)
            && !scopeFlags.contains(.package)

        let counted: Counted
        if wholeDisk {
            counted = countEverything(inventory, years: years, span: span, includeHidden: includeHidden)
        } else {
            var stack: [Int32] = []
            stack.reserveCapacity(1024)
            if scopeFlags.contains(.directory), !scopeFlags.contains(.package) {
                stack.append(scope)
            }
            let index = children ?? ChildIndex(inventory)
            counted = count(
                inventory,
                from: stack,
                index: index,
                years: years,
                span: span,
                includeHidden: includeHidden
            )
        }
        guard !Task.isCancelled else { return .empty }
        let yearBytes = counted.bytes
        let yearItems = counted.items
        let unknown = counted.unknown

        var bands = (0..<span).reversed()
            .filter { yearItems[$0] > 0 }
            .map {
                Band(
                    year: YearTable.firstYear + $0,
                    allocated: yearBytes[$0],
                    items: yearItems[$0]
                )
            }
        if unknown.items > 0 {
            // Never merged into a year: a date nobody knows is not a date.
            bands.append(Band(year: nil, allocated: unknown.bytes, items: unknown.items))
        }
        return Self(
            bands: bands,
            total: counted.total,
            cloudOnlyItems: counted.cloudOnly,
            isPartial: wasBlind || counted.partial
        )
    }
}

// MARK: - The pass

extension Strata {

    /// What one walk of the tree counted.
    private struct Counted {
        var bytes: [Int64]
        var items: [Int]
        var total: Int64
        var unknown: (bytes: Int64, items: Int)
        var cloudOnly: Int
        var partial: Bool
    }

// A binding several columns deep closes on one line. Indenting each one
// would push the loop inside past the line limit, to say nothing of what it
// would do to read: the nesting carries no meaning, it is one
// `withUnsafeBufferPointer` per column and nothing else.
// swiftlint:disable closure_end_indentation
    /// Every live entry on the disk, in the order the index holds them.
    ///
    /// This is the same set of nodes the walk below visits from the root, and
    /// it is the reason: a package's contents are recognised by the flag they
    /// already carry rather than by never being descended into, so no tree
    /// has to be walked to leave them out. Sequential reads of three columns
    /// instead of a stack and a child lookup per node.
    /// `StrataTests.bothPassesAgree` is what holds the two together.
    private static func countEverything(
        _ inventory: Inventory,
        years: YearTable,
        span: Int,
        includeHidden: Bool = true
    ) -> Counted {
        var yearBytes = [Int64](repeating: 0, count: span)
        var yearItems = [Int](repeating: 0, count: span)
        var unknown = (bytes: Int64(0), items: 0)
        var cloudOnly = 0
        var total: Int64 = 0
        var partial = false

        // Anything inside a package is counted as the package, and anything
        // removed is a tombstone — neither is reached by the walk either.
        let skip = Inventory.Flags.removed.rawValue | Inventory.Flags.insidePackage.rawValue
            | (includeHidden ? 0 : Inventory.Flags.hiddenTree.rawValue)
        let blind = Inventory.Flags.unreadable.rawValue
            | Inventory.Flags.incompleteSubtree.rawValue
        let directory = Inventory.Flags.directory.rawValue
        let package = Inventory.Flags.package.rawValue

        inventory.flags.withUnsafeBufferPointer { flagColumn in
        inventory.allocatedSize.withUnsafeBufferPointer { sizeColumn in
        inventory.modified.withUnsafeBufferPointer { dateColumn in
        yearBytes.withUnsafeMutableBufferPointer { bytes in
        yearItems.withUnsafeMutableBufferPointer { items in
        years.withDaysBanded { banded, firstDay, bandOffset in
            for node in 1..<flagColumn.count {
                if node & 8191 == 0, Task.isCancelled { return }
                let flags = flagColumn[node]
                if flags & skip != 0 { continue }
                if flags & blind != 0 { partial = true }
                if flags & directory != 0, flags & package == 0 { continue }
                if flags & Inventory.Flags.symbolicLink.rawValue != 0 { continue }

                if flags & Inventory.Flags.dataless.rawValue != 0 { cloudOnly += 1 }
                let size = sizeColumn[node]
                total += size

                let stamp = dateColumn[node]
                let slot = band(
                    of: stamp, in: banded, firstDay: firstDay, offset: bandOffset, years: years
                )
                guard slot >= 0, slot < span else {
                    // A date outside the table is still a date, but it is not
                    // a year this can name.
                    unknown.bytes += size
                    unknown.items += 1
                    continue
                }
                bytes[slot] += size
                items[slot] += 1
            }
        }}}}}}
// swiftlint:enable closure_end_indentation

        return Counted(
            bytes: yearBytes,
            items: yearItems,
            total: total,
            unknown: unknown,
            cloudOnly: cloudOnly,
            partial: partial
        )
    }

    /// Which band a timestamp falls in, or `-1` for one this pass cannot name.
    ///
    /// The table answers all but two days a year outright; those, and dates
    /// off the end of it, go the long way round — which is correct and rare,
    /// and is why the table can be a byte per day.
    private static func band(
        of stamp: Int32,
        in banded: UnsafeBufferPointer<UInt8>,
        firstDay: Int,
        offset: Int,
        years: YearTable
    ) -> Int {
        guard stamp != Inventory.unknownDate else { return -1 }
        let day = YearTable.day(of: stamp) - firstDay
        if day >= 0, day < banded.count {
            let band = banded[day]
            if band != YearTable.boundary { return Int(band) + offset }
        }
        return years.year(of: stamp) - YearTable.firstYear
    }

    /// One walk of the tree, counting bytes by year. Used for a scoped view,
    /// where only what is under one folder counts.
    private static func count(
        _ inventory: Inventory,
        from start: [Int32],
        index: ChildIndex,
        years: YearTable,
        span: Int,
        includeHidden: Bool = true
    ) -> Counted {
        var stack = start
        var yearBytes = [Int64](repeating: 0, count: span)
        var yearItems = [Int](repeating: 0, count: span)
        var unknown = (bytes: Int64(0), items: 0)
        var cloudOnly = 0
        var total: Int64 = 0
        var partial = false

        let flagColumn = inventory.flags
        let sizeColumn = inventory.allocatedSize
        let dateColumn = inventory.modified

        // The counters are written a million times, and an Array checks its
        // own uniqueness on every write. Taking the buffers once turns two
        // atomic checks per file into two stores.
        yearBytes.withUnsafeMutableBufferPointer { bytes in
            yearItems.withUnsafeMutableBufferPointer { items in
                while let node = stack.popLast() {
                    if Task.isCancelled { return }
                    for child in index.children(of: node) {
                        let at = Int(child)
                        let flags = Inventory.Flags(rawValue: flagColumn[at])
                        if at & 8191 == 0, Task.isCancelled { return }
                        if flags.contains(.removed) { continue }
                        if !includeHidden, !flags.isDisjoint(with: .hiddenTree) { continue }
                        if flags.contains(.unreadable) || flags.contains(.incompleteSubtree) {
                            partial = true
                        }
                        if flags.contains(.directory), !flags.contains(.package) {
                            stack.append(child)
                            continue
                        }
                        if flags.contains(.symbolicLink) { continue }

                        if flags.contains(.dataless) { cloudOnly += 1 }
                        let size = sizeColumn[at]
                        total += size

                        let stamp = dateColumn[at]
                        guard stamp != Inventory.unknownDate else {
                            unknown.bytes += size
                            unknown.items += 1
                            continue
                        }
                        let slot = years.year(of: stamp) - YearTable.firstYear
                        guard slot >= 0, slot < span else {
                            // A date outside the table is still a date, but it
                            // is not a year this can name.
                            unknown.bytes += size
                            unknown.items += 1
                            continue
                        }
                        bytes[slot] += size
                        items[slot] += 1
                    }
                }
            }
        }

        return Counted(
            bytes: yearBytes,
            items: yearItems,
            total: total,
            unknown: unknown,
            cloudOnly: cloudOnly,
            partial: partial
        )
    }
}
