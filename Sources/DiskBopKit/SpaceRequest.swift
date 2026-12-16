//
//  SpaceRequest.swift
//  DiskBop
//

import DiskBopCore
import Foundation

/// Immutable inputs for one Space view. The complete input is captured before
/// handing work to another executor, including the column path for this scope.
struct SpaceRequest: Sendable {
    let inventory: Inventory
    let children: ChildIndex?
    let trail: [Int32]
    let query: FileQuery
    let key: String

    init(
        inventory: Inventory,
        children: ChildIndex?,
        scope: Int32,
        minimumVisibleBytes: Int64,
        includeHidden: Bool
    ) {
        self.inventory = inventory
        self.children = children.flatMap { $0.accounts(for: inventory) ? $0 : nil }
        trail = InventoryQuery.trail(to: scope, in: inventory)
        var query = FileQuery()
        query.minimumVisibleBytes = minimumVisibleBytes
        query.includeHidden = includeHidden
        self.query = query
        key = Self.key(
            revision: inventory.revision,
            scope: scope,
            minimumVisibleBytes: minimumVisibleBytes,
            includeHidden: includeHidden
        )
    }

    static func key(
        revision: UInt64, scope: Int32, minimumVisibleBytes: Int64, includeHidden: Bool
    ) -> String {
        "\(revision)-\(scope)-\(minimumVisibleBytes)-\(includeHidden)"
    }

    /// Synchronous work must fit comfortably in a frame. A tiny folder can
    /// still have a very wide parent, and every ancestor gets a column.
    var canDrawImmediately: Bool {
        guard let last = trail.last, Int(last) < inventory.count,
              inventory.descendants[Int(last)] <= 200_000 else { return false }
        guard let children else { return inventory.count < 25_000 }
        var budget = 25_000
        for parent in trail {
            budget -= children.children(of: parent).count
            if budget < 0 { return false }
        }
        return true
    }

    func read() async -> SpaceBoard {
        await SpaceBoard.read(trail, in: inventory, children: children, query: query, key: key)
    }
}

/// Keep enough to paint the last frame without holding the index it came from.
struct SpacePresentation {
    let location: FolderLocation
    let revision: UInt64
    let generation: UInt64
    let board: SpaceBoard
    let headline: String

    init(_ board: SpaceBoard, request: SpaceRequest, location: FolderLocation) {
        self.location = location
        self.board = board
        let inventory = request.inventory
        revision = inventory.revision
        generation = inventory.generation
        guard let column = board.columns.last, column.id > 0 else {
            headline = ""
            return
        }
        let whole = inventory.allocatedSize[0]
        let label = "\(column.name)  ·  \(column.total)"
        if whole == 0 || inventory.stoppedEarly || inventory.flags(of: 0).contains(.incompleteSubtree) {
            headline = "\(label) indexed"
        } else {
            let share = Double(inventory.allocatedSize[Int(column.id)]) / Double(whole)
            let percent = share.formatted(.percent.precision(.fractionLength(0)))
            headline = "\(label)  ·  \(percent) of indexed space"
        }
    }
}

/// Memoize display rows only. Returning to the root, drilling down and backing
/// up one level should each take one layout pass. Never retain the index here.
@MainActor
final class SpaceBoardCache {
    private var revision: UInt64?
    private var root: SpaceBoard?
    private var recent: [SpaceBoard] = []

    func board(for request: SpaceRequest) -> SpaceBoard? {
        if revision != request.inventory.revision {
            root = nil
            recent.removeAll()
            revision = request.inventory.revision
        }
        if root?.key == request.key { return root }
        if let match = recent.first(where: { $0.key == request.key }) { return match }
        guard request.canDrawImmediately else { return nil }
        let board = SpaceBoard.of(
            trail: request.trail,
            in: request.inventory,
            children: request.children ?? ChildIndex(request.inventory),
            query: request.query,
            key: request.key
        )
        guard board.key == request.key else { return nil }
        remember(board, for: request)
        return board
    }

    func remember(_ board: SpaceBoard, for request: SpaceRequest) {
        guard board.key == request.key, revision == request.inventory.revision else { return }
        if request.trail.last == 0 {
            root = board
        } else {
            recent.removeAll { $0.key == board.key }
            recent.append(board)
            if recent.count > 3 { recent.removeFirst() }
        }
    }
}
