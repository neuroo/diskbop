//
//  ToolSearch.swift
//  DiskBopCore
//

import Foundation

extension ToolStorage {
    /// Metadata for the page on screen. Keeping the location alongside each
    /// hit makes a model under a worktree distinguishable from a download.
    public struct FilePage: Sendable {
        public let results: QueryResults
        public let locations: [Int32: Location]

        public init(_ results: QueryResults, locations: [Int32: Location] = [:]) {
            self.results = results
            self.locations = locations
        }
    }

    /// The report owns disjoint subtrees. Walk just those subtrees, including
    /// dot files and locations which are themselves individual files. No new
    /// scan or full-size ownership table is needed when a filter changes.
    public static func files(
        in index: Inventory,
        children: ChildIndex,
        report: Report,
        owner: String? = nil,
        kind: Kind? = nil,
        query: FileQuery = FileQuery(),
        limit: Int = 100,
        after cursor: Int32? = nil,
        now: Date = Date()
    ) async -> FilePage {
        guard !Task.isCancelled, children.accounts(for: index), query.elsewhere == .any,
              let first = report.tools.first?.locations.first,
              first.revision == index.revision, first.count == index.count else { return FilePage(.none) }
        let start = DispatchTime.now()
        var filter = query
        filter.includeHidden = true
        let predicate = InventoryPredicate(filter, now: now, calendar: .current)
        var page = RankedFiles(filter, index: index, limit: limit, after: cursor)
        SearchNeedle(filter.searchText).bound { needle in
            index.withColumns { columns in
                var source: Int32 = 0
                for tool in report.tools {
                    guard owner == nil || owner == tool.name else { continue }
                    page.sources.append((source, tool))
                    for location in tool.locations {
                        if source & 1023 == 0, Task.isCancelled { return }
                        defer { source += 1 }
                        guard kind == nil || location.kind == kind else { continue }
                        func visit(_ node: Int) {
                            guard predicate.accepts(node, in: columns),
                                  columns.allocatedSize[node] >= filter.minimumBytes,
                                  needle.isEmpty || needle.matches(node, in: columns, index) else { return }
                            page.add(node, in: columns, floor: predicate.floor, source: source)
                        }
                        if InventoryQuery.isNavigable(location.node, in: index) {
                            InventoryQuery.walk(location.node, in: columns, children: children, visit: visit)
                            if Task.isCancelled { return }
                        } else {
                            visit(Int(location.node))
                        }
                    }
                }
            }
        }
        guard !Task.isCancelled else { return FilePage(.none) }
        return page.finish(start)
    }

    private struct RankedFiles {
        var ranked: TopEntries
        var sources: [(offset: Int32, tool: Tool)] = []
        var count = 0
        var below = 0
        var logical: Int64 = 0
        var allocated: Int64 = 0

        init(_ query: FileQuery, index: Inventory, limit: Int, after cursor: Int32?) {
            ranked = TopEntries(limit: limit, sort: query.sort)
            ranked.start(after: cursor, in: index)
        }

        mutating func add(_ node: Int, in columns: InventoryColumns, floor: Int64, source: Int32) {
            let bytes = columns.allocatedSize[node]
            if bytes < floor {
                below += 1
                return
            }
            logical += columns.logicalSize[node]
            allocated += bytes
            count += 1
            ranked.offer(node: Int32(node), size: bytes, modified: columns.modified[node], source: source)
        }

        mutating func finish(_ start: DispatchTime) -> FilePage {
            let shown = ranked.sorted()
            var locations: [Int32: Location] = [:]
            for (file, source) in zip(shown, ranked.sortedSources) {
                guard let group = sources.last(where: { $0.offset <= source }) else { continue }
                locations[file] = group.tool.locations[Int(source - group.offset)]
            }
            let results = QueryResults(
                nodes: shown,
                matchCount: count,
                matchedLogical: logical,
                matchedAllocated: allocated,
                hasMore: ranked.hasMore,
                hiddenBelowFloor: below,
                separateLeaves: 0,
                duration: Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e9
            )
            return FilePage(results, locations: locations)
        }
    }
}
