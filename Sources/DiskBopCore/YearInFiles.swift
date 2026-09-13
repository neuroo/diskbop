//
//  YearInFiles.swift
//  DiskBop
//

import Foundation

/// A truthful recap of what DiskBop watched happen on one disk.
///
/// Templated, never generated: every figure comes from a snapshot, the change
/// ring or the capacity log, and every one of them is labelled with what it
/// actually is — what DiskBop noticed, over a window that is stated. There are
/// no streaks, no scores and nothing to share, because a year of somebody's
/// files is not a competition.
public enum YearInFiles {

    public struct Named: Sendable, Equatable {
        public let name: String
        public let bytes: Int64
        public let path: String?
        /// What else has to be said about this one for the figure beside it to
        /// make sense — "only in iCloud", where the size on the disk is zero
        /// and saying so alone would look like a mistake.
        public let note: String?

        public init(name: String, bytes: Int64, path: String? = nil, note: String? = nil) {
            self.name = name
            self.bytes = bytes
            self.path = path
            self.note = note
        }

        /// "8.24 GiB", or "only in iCloud" where that is the whole story.
        public var sizePhrase: String {
            guard let note else { return ByteText.short(bytes) }
            return bytes > 0 ? "\(ByteText.short(bytes)) · \(note)" : note
        }
    }

    public struct Recap: Sendable, Equatable {
        /// The window the figures cover. Stated on the sheet, because a recap
        /// of three weeks is not a year and must not read like one.
        public let from: Date
        public let to: Date
        public let added: Int64
        public let removed: Int64
        public let busiest: (day: Date, bytes: Int64)?
        public let grew: Named?
        public let shrank: Named?
        public let trashed: Named?
        public let oldest: Named?
        public let largest: Named?
        /// Set when a folder was unreadable on either side of any comparison,
        /// which makes the totals floors rather than answers.
        public let isPartial: Bool

        public var net: Int64 { added - removed }

        public var days: Int {
            max(1, Int(to.timeIntervalSince(from) / 86_400))
        }

        public static func == (left: Self, right: Self) -> Bool {
            left.from == right.from && left.to == right.to
                && left.added == right.added && left.removed == right.removed
                && left.busiest?.day == right.busiest?.day
                && left.grew == right.grew && left.shrank == right.shrank
                && left.trashed == right.trashed && left.oldest == right.oldest
                && left.largest == right.largest && left.isPartial == right.isPartial
        }
    }

    /// Builds the recap from what is actually on disk.
    ///
    /// Snapshots are consecutive pairs, so a disk that grew and shrank back to
    /// where it started reports both movements rather than nothing — which is
    /// what happened, and what someone is asking about.
    public static func recap(
        snapshots: [DirectorySnapshot],
        changes: ChangeLog,
        inventory: Inventory?,
        now: Date = Date()
    ) -> Recap? {
        let ordered = snapshots.sorted { $0.takenAt < $1.takenAt }
        guard let first = ordered.first, let last = ordered.last, ordered.count > 1 else {
            return nil
        }

        var added: Int64 = 0
        var removed: Int64 = 0
        var busiest: (day: Date, bytes: Int64)?
        var isPartial = first.isPartial || last.isPartial

        for (before, after) in zip(ordered, ordered.dropFirst()) {
            let step = after.totalAllocated - before.totalAllocated
            if step > 0 { added += step } else { removed += -step }
            isPartial = isPartial || before.isPartial || after.isPartial
            if abs(step) > abs(busiest?.bytes ?? 0) {
                busiest = (after.takenAt, step)
            }
        }

        // What moved most over the whole window, not step by step: the folder
        // that ended the year furthest from where it started.
        // The root is not a folder that grew — it is the disk, and the disk's
        // own movement is the first two tiles.
        let span = InventoryDiff(from: first, to: last)
        let grew = span.grew.first { !$0.name.isEmpty }.map {
            Named(name: $0.name, bytes: $0.delta ?? 0)
        }
        let shrank = span.shrank.first { !$0.name.isEmpty }.map {
            Named(name: $0.name, bytes: abs($0.delta ?? 0))
        }

        let trashedItems = changes.records.filter { $0.operation == .trashed }
        let trashed = trashedItems.isEmpty
            ? nil
            : Named(
                name: Count.items(trashedItems.count),
                bytes: trashedItems.reduce(0) { $0 + $1.allocatedSize }
            )

        return Recap(
            from: first.takenAt,
            to: last.takenAt,
            added: added,
            removed: removed,
            busiest: busiest,
            grew: grew,
            shrank: shrank,
            trashed: trashed,
            oldest: inventory.flatMap(oldestFile),
            largest: inventory.flatMap(largestItem),
            isPartial: isPartial || span.isPartial
        )
    }

    /// The file whose contents were changed longest ago. Folders are skipped:
    /// a folder's date is the newest thing inside it, so the oldest folder is
    /// not a thing anyone owns.
    static func oldestFile(in inventory: Inventory) -> Named? {
        var best: Int32 = .max
        var at = -1
        for node in 0..<inventory.count {
            let flags = inventory.flags(of: node)
            guard !flags.contains(.directory), !flags.contains(.removed),
                  !flags.contains(.symbolicLink) else { continue }
            let date = inventory.modified[node]
            guard date != Inventory.unknownDate, date < best else { continue }
            best = date
            at = node
        }
        guard at >= 0 else { return nil }
        return Named(
            name: inventory.name(of: at),
            bytes: inventory.allocatedSize[at],
            path: inventory.path(of: at),
            note: inventory.flags(of: at).contains(.dataless) ? "only in iCloud" : nil
        )
    }

    /// The biggest single thing: a file, or a package, which is one item to
    /// the person who owns it however many files it holds.
    static func largestItem(in inventory: Inventory) -> Named? {
        var best: Int64 = 0
        var at = -1
        for node in 0..<inventory.count {
            let flags = inventory.flags(of: node)
            guard !flags.contains(.removed), !flags.contains(.insidePackage) else { continue }
            guard !flags.contains(.directory) || flags.contains(.package) else { continue }
            guard inventory.allocatedSize[node] > best else { continue }
            best = inventory.allocatedSize[node]
            at = node
        }
        guard at >= 0 else { return nil }
        return Named(
            name: inventory.name(of: at),
            bytes: best,
            path: inventory.path(of: at),
            note: inventory.flags(of: at).contains(.dataless) ? "only in iCloud" : nil
        )
    }
}
