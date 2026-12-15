//
//  ToolFileSearch.swift
//  DiskBopKit
//

import Foundation
import DiskBopCore

/// Search only the indexed metadata under the chosen tool folder. A date
/// belongs to the individual file, never to the folder holding it.
struct ToolFileSearch: Equatable, Sendable {
    enum Scope: String, CaseIterable, Sendable {
        case folder = "This folder"
        case nested = "All files"
    }

    var scope = Scope.folder
    var sort = FileQuery.Sort.largestFirst
    var text = ""
    var months = 0
    var minimum: Int64 = 0
    var owner: String?
    var kind: ToolStorage.Kind?

    static let pageSize = 100
    static let ages = [1, 3, 6, 12, 24]
    static let sizes: [Int64] = [1, 10, 100, 1_024].map { $0 * 1_048_576 }

    struct Page: Equatable, Sendable {
        let filter: ToolFileSearch
        let folder: Int32
        let after: Int32?

        private var query: FileQuery {
            var query = FileQuery()
            query.scope = folder
            query.includeHidden = true
            query.searchText = filter.text
            query.sort = filter.sort
            if filter.scope == .nested {
                query.minimumBytes = filter.minimum
                if filter.months > 0 { query.age = .olderThan(months: filter.months) }
            }
            return query
        }

        func read(
            in index: Inventory, children: ChildIndex, now: Date, report: ToolStorage.Report?
        ) async -> ToolStorage.FilePage {
            if let report {
                return await ToolStorage.files(
                    in: index,
                    children: children,
                    report: report,
                    owner: filter.owner,
                    kind: filter.kind,
                    query: query,
                    limit: pageSize,
                    after: after,
                    now: now
                )
            }
            return await ToolStorage.FilePage(read(in: index, children: children, now: now))
        }

        func read(in index: Inventory, children: ChildIndex, now: Date) async -> QueryResults {
            if filter.scope == .nested {
                return await InventoryQuery.search(
                    query, on: index, limit: pageSize, now: now, children: children, after: after
                )
            }
            return InventoryQuery.browse(
                folder, in: index, children: children, query: query, limit: pageSize, after: after
            )
        }
    }
}
