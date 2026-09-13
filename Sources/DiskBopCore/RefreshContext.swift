//
//  RefreshContext.swift
//  DiskBopCore
//

import Foundation

extension InventoryRefresh {

    /// Everything a refresh carries from one directory to the next.
    final class Context {
        /// Patched as nodes are appended rather than rebuilt afterwards, so
        /// the map the refresh walks down and the map the window browses with
        /// are the same one.
        var children: ChildIndex
        let reader: DirectoryReader
        let options: ScanOptions
        var buffers = ScanBuffers()
        var statistics = ScanStatistics()
        var outcome = RefreshOutcome()
        var changes: [FileChange] = []
        /// When this refresh looked, and when it had last looked, so every
        /// record it writes carries the window the change fell in.
        var noticedAt = Date()
        var previousCheck = Date()
        /// Directories a removal revealed as needing another look.
        var followUp: Set<Int32> = []
        /// Bytes already counted under another name, so a hard link that
        /// arrives during a refresh is not counted a second time.
        ///
        /// Built the first time a hard link turns up and not before. It is a
        /// walk of the whole flags column, and once the map stopped being
        /// rebuilt it was the last per-refresh cost that scaled with the disk
        /// rather than with what changed — 1.5 ms on three million entries to
        /// answer a question the great majority of refreshes never ask.
        private var counted: Set<UInt64>?
        /// Folders a change landed in, with what it did to their size. Node
        /// numbers here; they become paths once the refresh has finished, so
        /// the hot path never builds a string.
        var folderDeltas: [Int32: Int64] = [:]

        init(
            inventory: Inventory,
            children: ChildIndex?,
            options: ScanOptions,
            token: ScanToken
        ) {
            self.children = children ?? ChildIndex(inventory)
            self.options = options
            self.reader = DirectoryReader(
                options: options, rootDevice: inventory.deviceID, token: token
            )
        }

        /// Claims the storage for `fileID` on behalf of the name being looked
        /// at, and says whether another name had already claimed it.
        ///
        /// Building the set here rather than up front also fixes what the
        /// eager version got wrong: a name removed earlier in this same
        /// refresh no longer holds a claim on bytes it has stopped carrying.
        func storageIsClaimed(for fileID: UInt64, in inventory: Inventory) -> Bool {
            if counted == nil { counted = Self.namesCarryingStorage(in: inventory) }
            return counted?.insert(fileID).inserted == false
        }

        /// Other names for one set of hard-linked bytes, built the first time
        /// a carrier is removed and not before — which on almost every disk is
        /// never.
        private var namesByFile: [UInt64: [Int32]]?

        /// A name that still exists for `fileID` and is not carrying its bytes.
        func survivingName(for fileID: UInt64, in inventory: Inventory) -> Int? {
            if namesByFile == nil { namesByFile = Self.namesByFile(in: inventory) }
            guard let names = namesByFile?[fileID] else { return nil }
            return names.map(Int.init).first { node in
                let flags = inventory.flags(of: node)
                return flags.contains(.duplicateLink) && !flags.contains(.removed)
            }
        }

        /// Every hard-linked entry, by the bytes it points at.
        private static func namesByFile(in inventory: Inventory) -> [UInt64: [Int32]] {
            var names: [UInt64: [Int32]] = [:]
            let wanted = Inventory.Flags.hardLinked.rawValue
            for node in 0..<inventory.count where inventory.flags[node] & wanted != 0 {
                names[inventory.fileID[node], default: []].append(Int32(node))
            }
            return names
        }

        /// The names currently carrying the allocation for shared bytes.
        private static func namesCarryingStorage(in inventory: Inventory) -> Set<UInt64> {
            let wanted = Inventory.Flags.hardLinked.rawValue
            let unwanted = Inventory.Flags.duplicateLink.rawValue
                | Inventory.Flags.removed.rawValue
            var names: Set<UInt64> = []
            for node in 0..<inventory.count
            where inventory.flags[node] & wanted != 0 && inventory.flags[node] & unwanted == 0 {
                names.insert(inventory.fileID[node])
            }
            return names
        }

        /// Writes down one thing that happened, with the window it happened
        /// in.
        ///
        /// Directories are left out: the Changes screen gets folder movements
        /// from the snapshot diff, and recording every folder here as well
        /// would report the same growth twice. A package is a file for this
        /// purpose, because that is how it is shown.
        func note(_ operation: FileChange.Operation, at node: Int, in inventory: Inventory) {
            let flags = inventory.flags(of: node)
            guard !flags.contains(.directory) || flags.contains(.package) else { return }
            let parent = Int(inventory.parent[node])
            changes.append(FileChange(
                noticedAt: noticedAt,
                previousCheck: previousCheck,
                operation: operation,
                fileID: inventory.fileID[node],
                parentFileID: parent >= 0 ? inventory.fileID[parent] : 0,
                name: inventory.name(of: node),
                path: inventory.path(of: node),
                allocatedSize: inventory.allocatedSize[node],
                modified: inventory.modified[node]
            ))
        }

        /// Turns the paths a change notification named into nodes, shallowest
        /// first.
        ///
        /// Every one of them is read, including a directory whose ancestor is
        /// also listed. Dropping the descendant was the obvious saving and it
        /// was wrong: re-reading a parent lists that parent's own entries and
        /// learns nothing about what changed inside a child directory that
        /// already existed. FSEvents routinely names both, so the index simply
        /// stopped tracking those changes.
        ///
        /// Shallowest first so that a removal cascades before anything below
        /// it is visited; `refresh` skips what a parent has already tombstoned.
        func resolve(_ paths: [String], in inventory: Inventory) -> [Int32] {
            var nodes: Set<Int32> = []
            for path in paths {
                if let node = children.node(for: path, in: inventory),
                   inventory.isDirectory(Int(node)),
                   !inventory.flags(of: Int(node)).contains(.removed) {
                    nodes.insert(node)
                } else {
                    outcome.unresolved += 1
                }
            }
            return nodes.sorted { depth(of: $0, in: inventory) < depth(of: $1, in: inventory) }
        }

        private func depth(of node: Int32, in inventory: Inventory) -> Int {
            var depth = 0
            var current = Int(inventory.parent[Int(node)])
            while current >= 0 {
                depth += 1
                current = Int(inventory.parent[current])
            }
            return depth
        }
    }
}
