//
//  SpaceTrail.swift
//  DiskBopCore
//

/// What the big things below a folder are, which is the question browsing
/// cannot answer.
///
/// Browsing tells you what is in this folder. On a real disk the thing worth
/// deleting is four or five folders further down, and finding it that way is
/// four or five clicks of reading lists where one row is obviously the answer.
/// This pass skips them.
public enum SpaceTrail {

    /// One of the biggest things below a folder.
    public struct Heavy: Sendable, Equatable, Identifiable {
        public let node: Int32
        public let allocated: Int64
        public let modified: Int32

        public var id: Int32 { node }

        public init(node: Int32, allocated: Int64, modified: Int32) {
            self.node = node
            self.allocated = allocated
            self.modified = modified
        }
    }

    /// What the biggest things below a folder are, and what share of it they
    /// come to.
    public struct Weight: Sendable, Equatable {
        /// Biggest first.
        public let items: [Heavy]
        /// Every file below the folder, added up — not the folder's own total,
        /// which includes the directories themselves.
        public let total: Int64
        /// How many files were counted.
        public let count: Int
        /// True when something below the folder could not be read, so every
        /// figure here is a floor.
        public let isPartial: Bool

        public static let empty = Self(items: [], total: 0, count: 0, isPartial: false)

        public init(items: [Heavy], total: Int64, count: Int, isPartial: Bool) {
            self.items = items
            self.total = total
            self.count = count
            self.isPartial = isPartial
        }

        /// What the listed items come to.
        public var listedBytes: Int64 { items.reduce(0) { $0 + $1.allocated } }

        /// The share of everything below the folder that the listed items are.
        ///
        /// The number that decides how somebody spends the next ten minutes:
        /// near one, a handful of files is the whole problem and they can be
        /// dealt with now; near zero, the folder is thousands of small things
        /// and no amount of picking through it will help.
        public var listedShare: Double {
            total > 0 ? Double(listedBytes) / Double(total) : 0
        }
    }

    /// The biggest individual things anywhere below a folder, heaviest first.
    ///
    /// Walked down through the child map rather than filtered out of the whole
    /// index. `InventoryQuery.run` answers the same question and establishes
    /// that each of a million entries is inside the scope by walking it up to
    /// the root, which is the right trade when the scope is most of the disk
    /// and the wrong one here, where this runs on every click and the folder
    /// somebody just opened is usually a small part of the disk.
    ///
    /// A package is one item and is never entered, so a photo library is
    /// offered as the library — which is the only form in which anybody could
    /// act on it.
    public static func heaviest(
        under folder: Int32,
        in inventory: Inventory,
        children: ChildIndex,
        limit: Int = 40,
        floor: Int64 = 0,
        includeHidden: Bool = false
    ) -> Weight {
        guard folder >= 0, Int(folder) < inventory.count, children.accounts(for: inventory),
              !inventory.flags(of: Int(folder)).contains(.removed) else { return .empty }
        var page = TopEntries(limit: limit)
        var total: Int64 = 0
        var count = 0
        var isPartial = inventory.stoppedEarly
            || inventory.flags(of: Int(folder)).contains(.incompleteSubtree)
        var frontier: [Int32] = [folder]

        inventory.withColumns { columns in
            while let node = frontier.popLast() {
                if Task.isCancelled { return }
                for child in children.children(of: node) {
                    if count & 8191 == 0, Task.isCancelled { return }
                    let index = Int(child)
                    // See `InventoryQuery.browse`: walking a map that belongs
                    // to another state of the index must not be a read off the
                    // end of a column.
                    guard index > 0, index < columns.count else { continue }
                    let flags = Inventory.Flags(rawValue: columns.flags[index])
                    if flags.contains(.removed) { continue }
                    if flags.contains(.hidden), !includeHidden { continue }
                    if flags.contains(.unreadable) { isPartial = true }
                    if flags.contains(.symbolicLink) { continue }

                    // A package counts as the one item macOS shows, and is not
                    // descended into.
                    if flags.contains(.directory), !flags.contains(.package) {
                        frontier.append(child)
                        continue
                    }

                    let size = columns.allocatedSize[index]
                    total += size
                    count += 1
                    if size >= floor { page.offer(node: child, size: size) }
                }
            }
        }
        let items = page.sorted().map { child in
            Heavy(
                node: child,
                allocated: inventory.allocatedSize[Int(child)],
                modified: inventory.modified[Int(child)]
            )
        }
        return Weight(
            items: items,
            total: total,
            count: count,
            isPartial: isPartial
        )
    }
}
