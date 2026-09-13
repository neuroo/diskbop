//
//  StorageGroups.swift
//  DiskBopCore
//

import Foundation

/// Which entries share their bytes with which.
///
/// `Inventory.sharingStorage(with:)` walks the whole index to answer for one
/// node, and three view bodies were calling it per redraw — a pass over a
/// million entries to decide whether to draw one sentence, forty times a
/// second. This is the same answer, built once.
///
/// **Almost every disk has none of this**, and that case costs nothing: only
/// the file ids that actually take part in sharing are collected, and
/// `cloneIDs` is empty on a disk with no clones and no hard links, so there is
/// nothing to walk and nothing to hold.
public struct StorageGroups: Sendable {

    /// Storage identity to the entries carrying it. Only identities with
    /// something to say are here.
    private let byIdentity: [UInt64: [Int32]]

    public var isEmpty: Bool { byIdentity.isEmpty }

    public init(_ inventory: Inventory) {
        guard !inventory.cloneIDs.isEmpty else {
            byIdentity = [:]
            return
        }
        // The identities worth looking for: what a copy points at, and the
        // copies themselves. Everything else on the disk is its own, and
        // collecting it would be a map the size of the index.
        var wanted = Set(inventory.cloneIDs.keys)
        wanted.formUnion(inventory.cloneIDs.values)

        var found: [UInt64: [Int32]] = [:]
        found.reserveCapacity(wanted.count)
        for node in 0..<inventory.count {
            let flags = inventory.flags(of: node)
            guard !flags.contains(.removed), !flags.contains(.directory) else { continue }
            let own = inventory.fileID[node]
            let identity = inventory.cloneIDs[own] ?? own
            guard wanted.contains(identity) else { continue }
            found[identity, default: []].append(Int32(node))
        }
        // A group of one is a file that shares with nothing, which is the
        // answer "no" taking up space.
        byIdentity = found.filter { $0.value.count > 1 }
    }

    /// The other entries carrying the same bytes as `node`, if any.
    public func sharing(with node: Int, in inventory: Inventory) -> [Int32] {
        guard !byIdentity.isEmpty, node >= 0, node < inventory.count else { return [] }
        let own = inventory.fileID[node]
        let identity = inventory.cloneIDs[own] ?? own
        guard let group = byIdentity[identity] else { return [] }
        return group.filter { $0 != Int32(node) }
    }

    public func shares(_ node: Int, in inventory: Inventory) -> Bool {
        !sharing(with: node, in: inventory).isEmpty
    }
}
