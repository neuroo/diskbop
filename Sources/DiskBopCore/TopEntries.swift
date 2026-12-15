//
//  TopEntries.swift
//  DiskBopCore
//

/// Keep a bounded page in one pass. A binary heap is cheap until the input
/// arrives in date order and every entry replaces the root. Collect the next
/// batch and partition it in place instead. The full sort is just one page.
struct TopEntries {
    private struct Slot {
        let rank: Int64
        let node: Int32
        var source: Int32 = 0

        /// Stable order across pages even when every file is the same size.
        func beats(_ other: Self) -> Bool {
            rank > other.rank || (rank == other.rank && node < other.node)
        }
    }

    private let limit: Int
    private let trimAt: Int
    private let oldest: Bool
    private var cursor: Slot?
    private var accepted = 0

    var hasMore: Bool { accepted > limit }
    private var slots: [Slot] = []
    private var threshold = Slot(rank: .min, node: .max)

    init(limit: Int, sort: FileQuery.Sort = .largestFirst) {
        self.limit = min(max(0, limit), Int(Int32.max))
        trimAt = max(64, self.limit * 2)
        oldest = sort == .oldestFirst
        slots.reserveCapacity(min(128, self.limit))
    }

    mutating func start(after node: Int32?, in inventory: Inventory) {
        guard let node, node > 0, Int(node) < inventory.count else { return }
        cursor = slot(node, inventory.allocatedSize[Int(node)], inventory.modified[Int(node)])
    }

    private func slot(_ node: Int32, _ size: Int64, _ modified: Int32) -> Slot {
        let rank = oldest ? (modified == Inventory.unknownDate ? Int64.min : -Int64(modified)) : size
        return Slot(rank: rank, node: node)
    }

    mutating func offer(node: Int32, size: Int64, modified: Int32 = 0, source: Int32 = 0) {
        var slot = slot(node, size, modified)
        slot.source = source
        if let cursor, !cursor.beats(slot) { return }
        accepted += 1
        if !slot.beats(threshold) || limit == 0 { return }
        slots.append(slot)
        if slots.count >= trimAt { trim() }
    }

    mutating func sorted() -> [Int32] {
        if slots.count > limit { trim() }
        slots.sort { $0.beats($1) }
        return slots.map(\.node)
    }

    /// Optional attribution only for the last sorted page, without building
    /// a reverse map for the rest of the disk.
    var sortedSources: [Int32] { slots.map(\.source) }

    /// Keep the best 'limit' and identify the last of those so subsequent
    /// worse candidates cost one comparison and no allocations.
    private mutating func trim() {
        let last = limit - 1
        slots.withUnsafeMutableBufferPointer { buffer in
            var low = 0
            var high = buffer.count - 1
            var remaining = 32
            while low < high {
                if remaining == 0 || high - low <= 12 {
                    buffer[low...high].sort { $0.beats($1) }
                    break
                }
                remaining -= 1
                let middle = (low + high) / 2
                if buffer[middle].beats(buffer[low]) { buffer.swapAt(middle, low) }
                if buffer[high].beats(buffer[low]) { buffer.swapAt(high, low) }
                if buffer[high].beats(buffer[middle]) { buffer.swapAt(high, middle) }
                let pivot = buffer[middle]
                var left = low
                var right = high
                while left <= right {
                    while buffer[left].beats(pivot) { left += 1 }
                    while pivot.beats(buffer[right]) { right -= 1 }
                    if left <= right {
                        buffer.swapAt(left, right)
                        left += 1
                        right -= 1
                    }
                }
                if last <= right {
                    high = right
                } else if last >= left {
                    low = left
                } else {
                    break
                }
            }
        }
        threshold = slots[last]
        slots.removeLast(slots.count - limit)
    }
}
