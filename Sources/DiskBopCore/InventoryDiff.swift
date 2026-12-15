//
//  InventoryDiff.swift
//  DiskBopCore
//

import Foundation

/// What changed between two pictures of the same disk.
///
/// Two snapshots, or a snapshot and the live index. The join is on the
/// triple of file id, parent's file id and name — never the file id alone.
/// macOS reuses ids, so a folder deleted and another created in the same place
/// can inherit the number, and a blind join reports that as a folder that
/// grew. On the triple it reports a folder gone and another new, which is what
/// happened.
public struct InventoryDiff: Sendable {

    public struct FolderChange: Sendable, Equatable, Identifiable {
        public enum Kind: Sendable, Equatable {
            case grew
            case shrank
            case appeared
            case disappeared
            /// Readable on one side and not the other, so no honest delta
            /// exists. Shown as "at least", never as a decrease.
            case unknown
        }

        public let name: String
        public let key: DirectorySnapshot.Key
        public let before: Int64?
        public let after: Int64?
        public let kind: Kind

        public var id: DirectorySnapshot.Key { key }

        /// `nil` where a delta would be a guess.
        public var delta: Int64? {
            guard kind != .unknown, let before, let after else {
                return kind == .appeared ? after : (kind == .disappeared ? before.map { -$0 } : nil)
            }
            return after - before
        }

        public var magnitude: Int64 { delta.map(abs) ?? 0 }
    }

    public let from: Date
    public let to: Date
    public let changes: [FolderChange]
    /// True when either side had folders it could not read, so every total is
    /// a floor and a decrease might not be one.
    public let isPartial: Bool

    public var grew: [FolderChange] { changes.filter { $0.kind == .grew || $0.kind == .appeared } }
    public var shrank: [FolderChange] {
        changes.filter { $0.kind == .shrank || $0.kind == .disappeared }
    }

    /// Net increases and decreases in the files directly held by each folder.
    /// A subtree's growth appears in every ancestor, so adding row magnitudes
    /// would count a single deep download once per level.
    public let bytesAdded: Int64
    public let bytesRemoved: Int64

    public init(from before: DirectorySnapshot, to after: DirectorySnapshot) {
        self.from = before.takenAt
        self.to = after.takenAt
        self.isPartial = before.isPartial || after.isPartial

        let old = before.byKey
        let new = after.byKey
        var changes: [FolderChange] = []
        changes.reserveCapacity(max(old.count, new.count) / 4 + 8)

        for (key, folder) in new {
            guard let was = old[key] else {
                changes.append(FolderChange(
                    name: folder.name,
                    key: key,
                    before: nil,
                    after: folder.allocatedSize,
                    kind: Self.blind(folder) ? .unknown : .appeared
                ))
                continue
            }
            // A folder that could not be fully read on either side has a
            // total that is a floor, and the difference between two floors is
            // not a delta. Worth reporting when the number moved *or* when the
            // coverage itself changed, because the same number can mean
            // something different once part of a folder stops being readable.
            let wasBlind = Self.blind(was)
            let isBlind = Self.blind(folder)
            if wasBlind || isBlind {
                guard wasBlind != isBlind || was.allocatedSize != folder.allocatedSize else {
                    continue
                }
                changes.append(FolderChange(
                    name: folder.name,
                    key: key,
                    before: was.allocatedSize,
                    after: folder.allocatedSize,
                    kind: .unknown
                ))
                continue
            }

            guard was.allocatedSize != folder.allocatedSize else { continue }
            changes.append(FolderChange(
                name: folder.name,
                key: key,
                before: was.allocatedSize,
                after: folder.allocatedSize,
                kind: folder.allocatedSize > was.allocatedSize ? .grew : .shrank
            ))
        }

        for (key, folder) in old where new[key] == nil {
            changes.append(FolderChange(
                name: folder.name,
                key: key,
                before: folder.allocatedSize,
                after: nil,
                kind: Self.blind(folder) ? .unknown : .disappeared
            ))
        }

        let totals = Self.movement(changes)
        bytesAdded = totals.added
        bytesRemoved = totals.removed
        self.changes = changes.sorted { $0.magnitude > $1.magnitude }
    }

    private static func blind(_ folder: DirectorySnapshot.Folder) -> Bool {
        let flags = Inventory.Flags(rawValue: folder.flags)
        return !flags.isDisjoint(with: [.incompleteSubtree, .unreadable, .stoppedEarly])
    }

    private static func movement(_ changes: [FolderChange]) -> (added: Int64, removed: Int64) {
        var direct: [UInt64: Int64] = [:]
        var unknown: Set<UInt64> = []
        for change in changes {
            let key = change.key
            guard let delta = change.delta else {
                unknown.insert(key.fileID)
                if !key.name.isEmpty { unknown.insert(key.parentFileID) }
                continue
            }
            direct[key.fileID, default: 0] += delta
            if !key.name.isEmpty { direct[key.parentFileID, default: 0] -= delta }
        }
        var added: Int64 = 0
        var removed: Int64 = 0
        for (folder, delta) in direct where !unknown.contains(folder) {
            if delta > 0 { added += delta } else { removed -= delta }
        }
        return (added, removed)
    }

    /// Against the live index.
    public init(from before: DirectorySnapshot, to inventory: Inventory, now: Date = Date()) {
        self.init(from: before, to: DirectorySnapshot(of: inventory, takenAt: now))
    }

    /// The changes directly inside one folder, for the Changes tab, which
    /// shows a location rather than a whole disk.
    ///
    /// A folder is never inside itself. A filesystem that reports a parent id
    /// of zero for the root — and some do — would otherwise put the root in
    /// its own list, as a nameless row the size of the whole disk.
    public func inside(_ parentFileID: UInt64) -> [FolderChange] {
        changes.filter { $0.key.parentFileID == parentFileID && $0.key.fileID != parentFileID }
    }
}
