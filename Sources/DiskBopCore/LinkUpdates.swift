//
//  LinkUpdates.swift
//  DiskBopCore
//

extension InventoryRefresh {
    /// An arrival can create a second name for a previously single-link file
    /// in an untouched folder. Likewise an entire graft can contain another
    /// name. Reconcile only the IDs involved, after all removals and arrivals.
    struct LinkUpdates {
        private struct Value {
            let bytes: Int64
            let logical: Int64
            let modified: Int32
            let shared: Bool
        }

        private var values: [UInt64: Value] = [:]

        mutating func observe(_ entry: ScannedEntry) {
            guard entry.fileID != 0 else { return }
            values[entry.fileID] = Value(
                bytes: entry.allocatedSize,
                logical: entry.logicalSize,
                modified: entry.modified,
                shared: entry.flags & Inventory.Flags.hardLinked.rawValue != 0
            )
        }

        mutating func observe(_ node: Int, in index: Inventory) {
            let id = index.fileID[node]
            guard id != 0 else { return }
            values[id] = Value(
                bytes: index.allocatedSize[node],
                logical: index.logicalSize[node],
                modified: index.modified[node],
                shared: true
            )
        }

        mutating func orphan(_ node: Int, in index: Inventory) {
            // A newly observed name has more recent data than the one removed.
            if values[index.fileID[node]] == nil { observe(node, in: index) }
        }

        func settle(in index: inout Inventory, context: Context) {
            guard !values.isEmpty else { return }
            // No dictionary of every file on disk. A small negative filter
            // avoids hashing every ID when just a few links changed.
            var possible = [Bool](repeating: false, count: 65_536)
            for id in values.keys { possible[Int(id & 0xFFFF)] = true }
            var claimed = Set<UInt64>()
            let skip: Inventory.Flags = [.directory, .removed, .symbolicLink]
            for node in 1..<index.count {
                let id = index.fileID[node]
                guard possible[Int(id & 0xFFFF)], let value = values[id],
                      index.flags(of: node).isDisjoint(with: skip) else { continue }
                let duplicate = !claimed.insert(id).inserted
                var flags = index.flags(of: node)
                flags.subtract([.hardLinked, .duplicateLink])
                if value.shared || duplicate { flags.insert(.hardLinked) }
                if duplicate { flags.insert(.duplicateLink) }
                let bytes = duplicate ? 0 : value.bytes
                let delta = Delta(
                    logical: value.logical - index.logicalSize[node],
                    allocated: bytes - index.allocatedSize[node],
                    newest: value.modified
                )
                if index.flags[node] != flags.rawValue { index.flags[node] = flags.rawValue }
                if delta.logical != 0 { index.logicalSize[node] = value.logical }
                if delta.allocated != 0 { index.allocatedSize[node] = bytes }
                let changedDate = index.modified[node] != value.modified
                if changedDate { index.modified[node] = value.modified }
                if delta.allocated != 0 || delta.logical != 0 || changedDate {
                    carry(delta, from: Int(index.parent[node]), in: &index, context: context)
                }
            }
        }
    }
}
