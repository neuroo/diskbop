//
//  InventoryCoverage.swift
//  DiskBopCore
//

/// What an index says it has and has not seen, kept true across a refresh:
/// permission to read a folder can be taken away or given back between one and
/// the next, and neither is a file being created or deleted.
extension Inventory {

    /// Records that a directory could not be read, so every total above it is
    /// a floor rather than an answer.
    ///
    /// A refresh needs this as much as a scan does: permission to read a
    /// folder can be taken away between one and the next, and the refresh used
    /// to treat "cannot open" as "gone" and tombstone the whole subtree — a
    /// denied enumeration presented as a mass deletion, which is the one thing
    /// the coverage invariant exists to prevent.
    mutating func markUnreadable(_ node: Int, errorCode: Int32) {
        // The list is what says a hole is recorded, not the flag. A grafted
        // subtree arrives with its flags already on it and its holes not yet
        // in this inventory's list, so testing the flag skipped exactly the
        // case this is called for.
        guard node >= 0, node < count,
              !unreadable.contains(where: { $0.node == Int32(node) }) else { return }
        flags[node] |= Flags.unreadable.rawValue
        unreadable.append(UnreadableDirectory(node: Int32(node), errorCode: errorCode))
        markIncomplete(above: node)
    }

    /// Records that a directory can be read again, and takes back the doubt it
    /// cast over everything above it.
    ///
    /// The trail is cleared and then re-laid from whatever holes remain, which
    /// is exact and costs nothing: holes are rare, and a folder left marked
    /// incomplete forever describes a floor on a total that is now right.
    mutating func markReadable(_ node: Int) {
        guard flags(of: node).contains(.unreadable) else { return }
        flags[node] &= ~Flags.unreadable.rawValue
        repairCoverage()
    }

    /// Clear the old trails before marking surviving holes. Otherwise a
    /// still-marked sibling can stop propagation short of a shared ancestor.
    mutating func repairCoverage() {
        guard !unreadable.isEmpty else { return }
        for hole in unreadable {
            var current = Int(parent[Int(hole.node)])
            while current >= 0, flags[current] & Flags.incompleteSubtree.rawValue != 0 {
                flags[current] &= ~Flags.incompleteSubtree.rawValue
                current = Int(parent[current])
            }
        }
        let previous = unreadable
        unreadable = previous.filter { hole in
            let bits = flags[Int(hole.node)]
            return bits & Flags.removed.rawValue == 0 && bits & Flags.unreadable.rawValue != 0
        }
        for hole in unreadable { markIncomplete(above: Int(hole.node)) }
    }

    private mutating func markIncomplete(above node: Int) {
        var current = Int(parent[node])
        while current >= 0, flags[current] & Flags.incompleteSubtree.rawValue == 0 {
            flags[current] |= Flags.incompleteSubtree.rawValue
            current = Int(parent[current])
        }
    }
}
