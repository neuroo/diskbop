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
        var links = LinkUpdates()
        var removedHole = false
        var logsChanges = true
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
            let options = options.scoped(to: inventory.rootPath)
            self.children = children ?? ChildIndex(inventory)
            self.options = options
            self.reader = DirectoryReader(
                options: options, rootDevice: inventory.deviceID, token: token
            )
        }

        func finish(in inventory: inout Inventory) {
            if removedHole { inventory.repairCoverage() }
            links.settle(in: &inventory, context: self)
        }

        /// Writes down one thing that happened, with the window it happened
        /// in.
        ///
        /// Directories are left out: the Changes screen gets folder movements
        /// from the snapshot diff, and recording every folder here as well
        /// would report the same growth twice. A package is a file for this
        /// purpose, because that is how it is shown.
        func note(_ operation: FileChange.Operation, at node: Int, in inventory: Inventory) {
            guard logsChanges else { return }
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
            let root = inventory.rootPath
            let prefix = root == "/" ? "/" : root + "/"
            var pending = paths
            while !pending.isEmpty && !reader.token.isCancelled {
                let resolved = children.resolve(paths: pending, in: inventory)
                var fallback: Set<String> = []
                for path in pending {
                    if let node = resolved[path], inventory.isDirectory(Int(node)),
                       !inventory.flags(of: Int(node)).contains(.removed) {
                        nodes.insert(node)
                    } else if path != root, path.hasPrefix(prefix), let slash = path.lastIndex(of: "/") {
                        // FSEvents can mention a child inside a newly arrived
                        // tree without giving us its parent in the same batch.
                        // Re-read the nearest known folder once for all of them.
                        let parent = slash == path.startIndex ? "/" : String(path[..<slash])
                        if parent != path { fallback.insert(parent) }
                    } else {
                        outcome.unresolved += 1
                    }
                }
                pending = Array(fallback)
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
