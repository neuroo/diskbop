//
//  InventoryDiff.swift
//  DiskBopCore
//

import Foundation

/// What changed between two pictures of the same disk.
///
/// Two snapshots, or a snapshot and the live index. The join is on the
/// **triple** of file id, parent's file id and name — never the file id alone.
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

    public var bytesAdded: Int64 { grew.reduce(0) { $0 + ($1.delta ?? 0) } }
    public var bytesRemoved: Int64 { shrank.reduce(0) { $0 + abs($1.delta ?? 0) } }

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
                    kind: .appeared
                ))
                continue
            }
            // A folder that could not be fully read on either side has a
            // total that is a floor, and the difference between two floors is
            // not a delta. Worth reporting when the number moved *or* when the
            // coverage itself changed, because the same number can mean
            // something different once part of a folder stops being readable.
            let unreadable = Inventory.Flags.incompleteSubtree.rawValue
                | Inventory.Flags.unreadable.rawValue
            let wasBlind = (was.flags & unreadable) != 0
            let isBlind = (folder.flags & unreadable) != 0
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
                kind: .disappeared
            ))
        }

        self.changes = changes.sorted { $0.magnitude > $1.magnitude }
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
