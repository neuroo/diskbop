//
//  InventorySearch.swift
//  DiskBopCore
//

import Foundation

extension InventoryQuery {
    /// Split large, flat, interactive searches only. Each task reads disjoint
    /// ranges of the same immutable columns. Keep one bounded page per worker,
    /// then merge those small pages, including matches below the display floor.
    /// No worker waits on a lock in its loop. Cancellation follows the caller.
    public static func search(
        _ query: FileQuery,
        on inventory: Inventory,
        limit: Int = 500,
        now: Date = Date(),
        calendar: Calendar = .current,
        twins: Twins.Index? = nil,
        disk: VolumeIdentity? = nil,
        children: ChildIndex? = nil,
        after: Int32? = nil
    ) async -> QueryResults {
        guard !Task.isCancelled, isNavigable(query.scope, in: inventory) else { return .none }
        let start = DispatchTime.now()
        let count = inventory.count - 1
        let workers = min(4, ProcessInfo.processInfo.activeProcessorCount, count / 350_000)
        guard workers > 1, query.scope == 0, limit <= 4_096 else {
            let result = run(
                query,
                on: inventory,
                limit: limit,
                now: now,
                calendar: calendar,
                twins: twins,
                disk: disk,
                children: children,
                after: after
            )
            return Task.isCancelled ? .none : result
        }
        return await withTaskGroup(of: QueryResults.self) { group in
            for worker in 0..<workers {
                let first = 1 + worker * count / workers
                let end = 1 + (worker + 1) * count / workers
                group.addTask {
                    part(
                        query,
                        on: inventory,
                        limit: limit,
                        now: now,
                        calendar: calendar,
                        twins: twins,
                        disk: disk,
                        children: nil,
                        after: after,
                        range: first..<end
                    )
                }
            }
            var merged = Merge(limit: limit, sort: query.sort)
            for await page in group {
                if Task.isCancelled { return .none }
                merged.absorb(page, from: inventory)
            }
            return merged.results(since: start)
        }
    }

    private struct Merge {
        var ranked: TopEntries
        var count = 0
        var belowFloor = 0
        var allocated: Int64 = 0
        var logical: Int64 = 0
        var more = false

        init(limit: Int, sort: FileQuery.Sort) {
            ranked = TopEntries(limit: limit, sort: sort)
        }

        mutating func absorb(_ page: QueryResults, from index: Inventory) {
            count += page.matchCount
            belowFloor += page.hiddenBelowFloor
            logical += page.matchedLogical
            allocated += page.matchedAllocated
            more = more || page.hasMore
            for node in page.nodes {
                ranked.offer(
                    node: node,
                    size: index.allocatedSize[Int(node)],
                    modified: index.modified[Int(node)]
                )
            }
        }

        mutating func results(since start: DispatchTime) -> QueryResults {
            let nodes = ranked.sorted()
            let elapsed = DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds
            return QueryResults(
                nodes: nodes,
                matchCount: count,
                matchedLogical: logical,
                matchedAllocated: allocated,
                hasMore: more || ranked.hasMore,
                hiddenBelowFloor: belowFloor,
                separateLeaves: 0,
                duration: Double(elapsed) / 1e9
            )
        }
    }
}
