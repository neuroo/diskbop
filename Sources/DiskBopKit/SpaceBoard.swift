//
//  SpaceBoard.swift
//  DiskBop
//

import DiskBopCore

/// Everything the Space screen draws, worked out in one place.
///
/// A value rather than four `@State` properties, because they are only ever
/// right together: the columns, the pass that found the big files below, and
/// the rows made from it all describe one folder in one state of one index.
/// Assigned separately they are right in whatever order the assignments happen
/// to be written in, and a test can only check the parts rather than the thing.
struct SpaceBoard: Equatable {
    /// What this board was built from. Anything that would make it wrong is in
    /// here, and nothing else is.
    let key: String
    let columns: [SpaceColumn]
    let weight: SpaceTrail.Weight
    let heavy: [HeavyRow]

    static let empty = Self(key: "", columns: [], weight: .empty, heavy: [])

    static func read(
        _ trail: [Int32], in index: Inventory, children: ChildIndex?, query: FileQuery, key: String
    ) async -> Self {
        guard !Task.isCancelled else { return .empty }
        let map = children ?? ChildIndex(index)
        return of(trail: trail, in: index, children: map, query: query, key: key)
    }

    static func of(
        trail: [Int32],
        in inventory: Inventory,
        children: ChildIndex,
        query: FileQuery,
        key: String
    ) -> Self {
        let scope = trail.last ?? 0
        let weight = SpaceTrail.heaviest(
            under: scope,
            in: inventory,
            children: children,
            floor: query.visibilityFloor,
            includeHidden: query.includeHidden
        )
        guard !Task.isCancelled else { return .empty }
        return Self(
            key: key,
            columns: SpaceColumns.of(
                trail: trail,
                in: inventory,
                children: children,
                query: query
            ),
            weight: weight,
            heavy: SpaceColumns.heavyRows(weight, in: inventory, under: scope)
        )
    }
}
