//
//  Treemap.swift
//  DiskBopCore
//

/// A folder's contents as nested rectangles, area proportional to size.
///
/// This was in *Also not built* for a long time, on the grounds that walking
/// down answers the same question. For deciding what to do with a file that is
/// still true — the columns are better, because you can read a name and tick a
/// box. It is not true for the other thing a disk tool has to do, which is let
/// somebody take in a whole disk at a glance and *see* that one branch is most
/// of it. A list of twelve rows sorted by size says the same thing and does
/// not say it in one look.
///
/// Squarified, after Bruls, Huizing and van Wijk: laid out in rows whose tiles
/// are kept as near square as they can be, because a tile ten times wider than
/// it is tall cannot be compared with its neighbours by eye and cannot be
/// clicked.
public enum Treemap {

    public struct Tile: Sendable, Equatable, Identifiable {
        public let node: Int32
        /// In the unit rectangle the layout was asked for, origin top left.
        public let left: Double
        public let top: Double
        public let width: Double
        public let height: Double
        /// How deep below the folder being shown, for tinting.
        public let depth: Int
        /// True when this tile is a folder that was not opened up, because
        /// what is inside it is too small to draw.
        public let isLeaf: Bool

        /// A wide folder gets a single remainder tile. Its node is the parent
        /// folder, so the view can open the list without inventing a file.
        public let grouped: Int
        public let bytes: Int64

        /// A folder remains a real pointer target even when its files fill the box.
        /// Keep the same inset for all children so proportions within a folder hold.
        public var headerHeight: Double {
            !isLeaf && width >= 112 && height >= 76 ? 25 : 0
        }

        public var id: Int32 { grouped == 0 ? node : ~node }
    }

    public struct Rectangle: Sendable, Equatable {
        public var left: Double
        public var top: Double
        public var width: Double
        public var height: Double

        public init(left: Double, top: Double, width: Double, height: Double) {
            self.left = left
            self.top = top
            self.width = width
            self.height = height
        }

        var shortestSide: Double { min(width, height) }
        var area: Double { width * height }
    }

    /// The tiles for one folder, laid out inside `frame`.
    ///
    /// - Parameter smallest: a tile smaller than this is not drawn, and a
    ///   folder whose children would all be smaller is drawn whole instead of
    ///   opened up. Without it a disk of three million files produces three
    ///   million rectangles, almost all of them smaller than a pixel — which
    ///   is minutes of layout to draw a picture identical to the one that
    ///   stops at the point the eye does.
    public static func tiles(
        of folder: Int32,
        in inventory: Inventory,
        children: ChildIndex,
        frame: Rectangle,
        smallest: Double = 24,
        depth limit: Int = 6,
        includeHidden: Bool = false
    ) -> [Tile] {
        guard children.accounts(for: inventory), InventoryQuery.isNavigable(folder, in: inventory),
              frame.area.isFinite, frame.shortestSide > 0 else { return [] }
        var tiles: [Tile] = []
        place(
            folder,
            in: frame,
            depth: 0,
            limit: min(limit, 16),
            smallest: max(4, smallest),
            includeHidden: includeHidden,
            inventory: inventory,
            children: children,
            into: &tiles
        )
        return tiles
    }

    // swiftlint:disable:next function_parameter_count
    private static func place(
        _ folder: Int32,
        in frame: Rectangle,
        depth: Int,
        limit: Int,
        smallest: Double,
        includeHidden: Bool,
        inventory: Inventory,
        children: ChildIndex,
        into tiles: inout [Tile]
    ) {
        let items = weighted(
            children.children(of: folder),
            in: inventory,
            folder: folder,
            area: frame.area,
            includeHidden: includeHidden
        )
        guard !items.isEmpty else { return }

        for laid in squarify(items.map(\.size), in: frame) {
            if Task.isCancelled { return }
            let item = items[laid.index]
            let node = item.node
            let box = laid.box
            guard box.width >= 1, box.height >= 1 else { continue }
            let isDirectory = InventoryQuery.isNavigable(node, in: inventory)
            // Opened up only while there is room to see what is inside. Past
            // that the folder is one tile, which is the honest drawing of
            // "there is more here than this picture can show".
            let opens = item.grouped == 0 && isDirectory
                && depth < limit
                && box.shortestSide >= smallest
            let tile = Tile(
                node: node,
                left: box.left,
                top: box.top,
                width: box.width,
                height: box.height,
                depth: depth,
                isLeaf: !opens,
                grouped: item.grouped,
                bytes: item.bytes
            )
            tiles.append(tile)
            guard opens else { continue }
            let inset = Rectangle(
                left: box.left + 1,
                top: box.top + 1 + tile.headerHeight,
                width: box.width - 2,
                height: box.height - 2 - tile.headerHeight
            )
            guard inset.width > 2, inset.height > 2 else { continue }
            place(
                node,
                in: inset,
                depth: depth + 1,
                limit: limit,
                smallest: smallest,
                includeHidden: includeHidden,
                inventory: inventory,
                children: children,
                into: &tiles
            )
        }
    }

    private struct Weighted {
        let node: Int32
        let bytes: Int64
        let grouped: Int
        var size: Double { Double(bytes) }
    }

    /// Keep a bounded number of tiles relative to the available display
    /// area. Combine the exact remainder before laying out any rectangles,
    /// so the largest file still occupies its true share of the folder.
    private static func weighted(
        _ nodes: ArraySlice<Int32>,
        in inventory: Inventory,
        folder: Int32,
        area: Double,
        includeHidden: Bool
    ) -> [Weighted] {
        let limit = Int(min(2_048, max(8, area / 260)))
        var ranked = TopEntries(limit: limit)
        var count = 0
        var bytes: Int64 = 0
        for child in nodes {
            let index = Int(child)
            if index & 4095 == 0, Task.isCancelled { return [] }
            guard index > 0, index < inventory.count else { continue }
            let flags = inventory.flags(of: index)
            if flags.contains(.removed) || (!includeHidden && flags.contains(.hidden)) { continue }
            let size = inventory.allocatedSize[index]
            guard size > 0 else { continue }
            bytes += size
            count += 1
            ranked.offer(node: child, size: size)
        }
        let minimum = Double(bytes) * 4 / area
        var items: [Weighted] = []
        for child in ranked.sorted() {
            let weight = inventory.allocatedSize[Int(child)]
            if Double(weight) < minimum { break }
            items.append(Weighted(node: child, bytes: weight, grouped: 0))
            bytes -= weight
        }
        if bytes > 0 {
            let remainder = Weighted(node: folder, bytes: bytes, grouped: count - items.count)
            let offset = items.firstIndex { $0.bytes < bytes } ?? items.endIndex
            items.insert(remainder, at: offset)
        }
        return items
    }

    struct Laid {
        let index: Int
        let box: Rectangle
    }

    /// Bruls, Huizing and van Wijk: fill the shorter side of what is left with
    /// a row, adding tiles to it for as long as doing so makes the row's worst
    /// aspect ratio better rather than worse.
    static func squarify(_ weights: [Double], in frame: Rectangle) -> [Laid] {
        // Scaled here rather than by the caller, so the function is total: any
        // set of weights fills the frame exactly, and a caller cannot get the
        // picture wrong by forgetting to normalise.
        let total = weights.reduce(0, +)
        guard total > 0, frame.area > 0 else { return [] }
        let areas = weights.map { $0 * frame.area / total }

        var laid: [Laid] = []
        var remaining = frame
        var index = 0
        while index < areas.count {
            let side = remaining.shortestSide
            guard side > 0 else { break }
            let (row, next) = fill(areas, from: index, along: side)
            let rowTotal = row.reduce(0, +)
            let thickness = rowTotal / side
            var offset = 0.0
            for (position, area) in row.enumerated() {
                let length = side > 0 ? area / thickness : 0
                let box: Rectangle
                if remaining.width >= remaining.height {
                    box = Rectangle(
                        left: remaining.left,
                        top: remaining.top + offset,
                        width: thickness,
                        height: length
                    )
                } else {
                    box = Rectangle(
                        left: remaining.left + offset,
                        top: remaining.top,
                        width: length,
                        height: thickness
                    )
                }
                laid.append(Laid(index: index + position, box: box))
                offset += length
            }

            if remaining.width >= remaining.height {
                remaining = Rectangle(
                    left: remaining.left + thickness,
                    top: remaining.top,
                    width: max(remaining.width - thickness, 0),
                    height: remaining.height
                )
            } else {
                remaining = Rectangle(
                    left: remaining.left,
                    top: remaining.top + thickness,
                    width: remaining.width,
                    height: max(remaining.height - thickness, 0)
                )
            }
            index = next
        }
        return laid
    }

    /// Tiles for one row: keep adding while doing so makes the row's worst
    /// aspect ratio better rather than worse. One tile is always taken, or a
    /// row of nothing would loop forever.
    private static func fill(
        _ areas: [Double],
        from index: Int,
        along side: Double
    ) -> (row: [Double], next: Int) {
        var row: [Double] = []
        var total = 0.0
        var best = Double.infinity
        var smallest = Double.infinity
        var largest = 0.0
        var next = index
        while next < areas.count {
            let candidate = total + areas[next]
            smallest = min(smallest, areas[next])
            largest = max(largest, areas[next])
            let ratio = worstRatio(smallest, largest, total: candidate, side: side)
            if ratio > best { break }
            row.append(areas[next])
            total = candidate
            best = ratio
            next += 1
        }
        guard row.isEmpty, index < areas.count else { return (row, next) }
        return ([areas[index]], index + 1)
    }

    /// The worst aspect ratio in a row laid along `side`. Lower is squarer.
    private static func worstRatio(
        _ smallest: Double, _ largest: Double, total: Double, side: Double
    ) -> Double {
        guard smallest > 0, total > 0 else {
            return .infinity
        }
        let squared = side * side
        let totalSquared = total * total
        return max(squared * largest / totalSquared, totalSquared / (squared * smallest))
    }
}
