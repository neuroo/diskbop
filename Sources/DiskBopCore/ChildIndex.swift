//
//  ChildIndex.swift
//  DiskBopCore
//

/// Parent-to-children: what the columns cannot answer on their own.
///
/// The inventory itself stores only the parent of each node, which is all the
/// filters and the rollup need and costs four bytes an entry. Walking *down*
/// is what browsing and every refresh do, so the map that makes it cheap is
/// carried: eight megabytes a million entries, against an index that already
/// costs fifty-six and a half.
/// Held as counts and offsets rather than a dictionary of arrays. Three linear
/// passes over one column build it; a dictionary would hash a million keys and
/// allocate an array per folder, which measured slower than the refresh it was
/// there to serve.
///
/// A refresh patches this map rather than rebuilding it. Rebuilding cost
/// 6.9 ms at a million entries and 26 ms at three million, on every refresh,
/// whatever changed — the one per-refresh cost that scaled with the disk
/// instead of with the change. A folder that gains a child gets a row in
/// `patched` holding its whole list, and `children(of:)` answers from that row
/// instead of from the columns. Removals need nothing: they are tombstones,
/// and everything that reads this map already skips them.
///
/// Two measurements shaped it, both over a million entries:
///
/// - The row lookup is gated by a bitmap, not by the dictionary. Asking
///   the dictionary about every node during a full walk of the tree costs
///   29 ms — four times the rebuild it was meant to save. One bit per node,
///   tested first, costs 0.6 ms and is only allocated once something is
///   actually patched.
/// - Above four thousand patched folders the map is rebuilt instead. At
///   4,096 rows a full walk is 7.37 ms against 7.35 ms with none, and the rows
///   hold 352 KB; at 65,536 the walk is 8.58 ms and the rows 5.6 MB, which is
///   more than the rebuild is worth avoiding.
///
/// A patched map must be indistinguishable from a freshly built one, and it is
/// — new nodes are always numbered after everything already in the index, so
/// a row's appended tail is in the same ascending order the columns pass would
/// have produced. `RefreshTests` checks that against a rebuilt map after every
/// fixture it refreshes.
///
/// What this map cannot survive is `Inventory.compacted()`, which renumbers
/// every node. `InventoryRefresh.apply` owns both the compaction and the map
/// for exactly that reason, and hands back `nil` when it renumbers.
public struct ChildIndex: Sendable {
    /// `items[start[node]..<start[node + 1]]` are the children of `node`.
    private var start: [Int32]
    private var items: [Int32]
    /// Folders that have gained a child since the columns above were built,
    /// each holding its whole list of children — base and new together — so
    /// that answering from a row is still one slice rather than two ranges
    /// somebody has to remember to read both of.
    private var patched: [Int32: [Int32]]
    /// How many node numbers those rows hold between them.
    ///
    /// A row is a folder's **whole** child list, not the tail it gained, so
    /// one patch to a folder of a hundred thousand names copies four hundred
    /// kilobytes. Counting rows says nothing about that.
    private var patchedItems: Int
    /// One bit per node: is there a row in `patched` for it? Empty until the
    /// first patch, because an all-zero bitmap on every index would be
    /// 125 KB a million entries to say "no".
    private var patchedBits: [UInt64]
    /// How many nodes this map accounts for, which is what tells it apart from
    /// a map belonging to some other state of the index.
    private var nodeCount: Int
    /// Which index this map was built from. See `Inventory.generation`: the
    /// node count alone cannot tell two scans of an unchanged tree apart, and
    /// being wrong about that costs somebody their files.
    private let generation: UInt64

    public init(_ inventory: Inventory) {
        generation = inventory.generation
        let count = inventory.count
        start = [Int32](repeating: 0, count: count + 1)
        items = [Int32](repeating: 0, count: max(count - 1, 0))
        patched = [:]
        patchedItems = 0
        patchedBits = []
        nodeCount = count
        guard count > 1 else { return }

        for node in 1..<count {
            let owner = Int(inventory.parent[node])
            if owner >= 0 { start[owner + 1] += 1 }
        }
        for node in 1...count {
            start[node] += start[node - 1]
        }
        // Fill each row backwards from its end. These offsets then
        // point to row starts. Slide them one slot to the left instead
        // of copying another Int32 per indexed item for a scratch cursor.
        let end = start[count]
        for node in stride(from: count - 1, through: 1, by: -1) {
            let owner = Int(inventory.parent[node])
            guard owner >= 0 else { continue }
            start[owner + 1] -= 1
            items[Int(start[owner + 1])] = Int32(node)
        }
        for node in 0..<count { start[node] = start[node + 1] }
        start[count] = end
    }

    /// The slice itself, not a copy of it. Wrapping this in `Array(…)` was a
    /// fresh allocation of every child on every call, which for browsing a
    /// folder is the whole operation.
    public func children(of node: Int32) -> ArraySlice<Int32> {
        let index = Int(node)
        guard index >= 0 else { return [] }
        if hasRow(index), let row = patched[node] { return row[...] }
        guard index + 1 < start.count else { return [] }
        return items[Int(start[index])..<Int(start[index + 1])]
    }

    /// The node at `path`, or `nil` if the index has never seen it. Resolved by
    /// walking down from the root, so a path that leaves the scanned scope
    /// simply does not resolve rather than matching something else.
    public func node(for path: String, in inventory: Inventory) -> Int32? {
        guard accounts(for: inventory), !inventory.isEmpty else { return nil }
        let root = inventory.rootPath
        let prefix = root == "/" ? "/" : root + "/"
        if path == root || path == prefix { return 0 }
        guard path.hasPrefix(prefix) else { return nil }
        var remainder = path.dropFirst(prefix.count)
        if remainder.last == "/" { remainder.removeLast() }
        guard !remainder.isEmpty else { return nil }

        var current: Int32 = 0
        for component in remainder.split(separator: "/", omittingEmptySubsequences: false) {
            guard !component.isEmpty else { return nil }
            let wanted = Array(component.utf8)
            guard let next = children(of: current).first(where: { child in
                !inventory.flags(of: Int(child)).contains(.removed)
                    && inventory.nameMatches(Int(child), wanted)
            }) else { return nil }
            current = next
        }
        return current
    }

    // MARK: - Keeping it current

    /// Whether this map still accounts for every node in `inventory`.
    ///
    /// A tripwire rather than a proof, and it is the one mistake worth
    /// catching: a map kept across a compaction or a rescan describes a set of
    /// node numbers that have moved, and reading it would hand somebody the
    /// wrong folder's contents. One comparison, so a refresh can simply refuse
    /// a map it was handed in error and build its own.
    public func accounts(for inventory: Inventory) -> Bool {
        generation == inventory.generation && nodeCount == inventory.count
    }

    /// Records that `owner` has gained `child`, which the refresh calls for
    /// every node it appends.
    ///
    /// The first time a folder is patched its existing children are copied
    /// into the row, so that reading it stays one slice. That copy is the
    /// whole per-folder cost and it is a memcpy of four bytes a child.
    mutating func add(_ child: Int32, to owner: Int32) {
        nodeCount = max(nodeCount, Int(child) + 1)
        let index = Int(owner)
        guard index >= 0 else { return }
        if hasRow(index) {
            patched[owner, default: []].append(child)
            patchedItems += 1
        } else {
            var row = Array(children(of: owner))
            row.append(child)
            patchedItems += row.count
            patched[owner] = row
            setRow(index)
        }
    }

    /// True once carrying the rows costs more than rebuilding the columns.
    /// See the note above for the two figures that chose four thousand.
    /// When carrying the patch has stopped being cheaper than rebuilding.
    ///
    /// Two limits, because one of them was measuring the wrong thing. The row
    /// count came from a tree of about eighty-six children a folder, where
    /// 4,096 rows held 352 KB. A real disk has folders with tens of thousands
    /// of names in them, and a row is the folder's whole list: a running app
    /// was found holding **2,415 rows and 157 MB** — four hundred and fifty
    /// times the budget, and nowhere near the row limit that would have
    /// rebuilt it.
    ///
    /// So the second limit counts node numbers. A quarter of the index is the
    /// line: past it the patch has copied a quarter of every child list there
    /// is, and the rebuild that replaces the whole thing is one linear pass of
    /// a few milliseconds against megabytes held for as long as the app is
    /// open.
    var wantsRebuild: Bool {
        patched.count > 4096 || patchedItems > max(nodeCount / 4, Self.alwaysCarry)
    }

    /// Below this the rows are a quarter of a megabyte and carrying them is
    /// obviously right, whatever share of a small index they come to.
    private static let alwaysCarry = 65_536

    private func hasRow(_ index: Int) -> Bool {
        let word = index >> 6
        guard word < patchedBits.count else { return false }
        return patchedBits[word] & (1 << UInt64(index & 63)) != 0
    }

    private mutating func setRow(_ index: Int) {
        let word = index >> 6
        if word >= patchedBits.count {
            // Sized for the whole index at the first patch rather than grown a
            // word at a time, because every node is a candidate parent.
            let wanted = max(word + 1, (nodeCount + 63) >> 6)
            patchedBits.append(
                contentsOf: repeatElement(0, count: wanted - patchedBits.count)
            )
        }
        patchedBits[word] |= 1 << UInt64(index & 63)
    }
}
