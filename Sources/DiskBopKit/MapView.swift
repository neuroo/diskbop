//
//  MapView.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

/// A single Canvas keeps the drawing cost proportional to visible tiles.
struct MapView: View {

    let model: AppModel
    let disk: Disk
    let revision: UInt64

    private struct Input: Equatable {
        let revision: UInt64
        let scope: Int32
        let location: FolderLocation
        let size: CGSize
    }

    // Only the tiles large enough for text need names. Keep them with their
    // geometry so a new index can never label an old tile.
    private struct Chart: Sendable {
        let input: Input
        let tiles: [Treemap.Tile]
        let labels: [Int32: String]
    }

    var selection: Int32?
    @State private var chart: Chart?
    @State private var hovered: MapTarget?
    @State private var selected: MapTarget?
    @FocusState private var hasFocus: Bool

    private var location: FolderLocation {
        FolderLocation(model, disk: disk)
    }

    private func target(_ tile: Treemap.Tile) -> MapTarget? {
        guard let inventory = disk.inventory(at: revision),
              tile.node >= 0, Int(tile.node) < inventory.count else { return nil }
        return MapTarget(model: model, disk: disk, inventory: inventory, tile: tile)
    }

    var body: some View {
        VStack(spacing: 0) {
            heading
            Divider().overlay(Palette.cardEdge)
            GeometryReader { geometry in
                let input = Input(
                    revision: revision,
                    scope: model.query.scope,
                    location: location,
                    size: geometry.size
                )
                ZStack {
                    if let chart, chart.input.location == input.location {
                        if chart.tiles.isEmpty {
                            EmptyState(title: "No visible items with a size", symbol: "square.grid.2x2")
                        } else {
                            drawing(input)
                        }
                    } else {
                        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .task(id: input) {
                    guard let inventory = disk.inventory(at: revision) else { return }
                    let result = await Self.render(input, in: inventory, children: disk.childIndex)
                    guard !Task.isCancelled, let result, disk.inventory?.revision == input.revision,
                          input.location == location else { return }
                    if chart == nil, let selection {
                        selected = result.tiles.first { $0.id == selection }.flatMap(target)
                    } else {
                        selected = refreshed(selected, in: result, inventory: inventory)
                    }
                    hovered = refreshed(hovered, in: result, inventory: inventory)
                    chart = result
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            footer.frame(height: 58).padding(.horizontal, 18)
        }
        .background(Palette.surface)
    }

    private func drawing(_ input: Input) -> some View {
        Canvas { context, _ in draw(in: context) }
            .overlay {
                MapInput(
                    pick: { point, double in
                        guard current(input) else { return }
                        let tile = tile(at: point)
                        selected = tile.flatMap(target)
                        hasFocus = true
                        if double { selected?.open() }
                    },
                    context: { point in
                        guard current(input), let tile = tile(at: point) else { return nil }
                        selected = target(tile)
                        return selected?.menu()
                    }
                )
            }
            .focusable()
            .focusEffectDisabled()
            .focused($hasFocus)
            .onKeyPress(.escape) { selected = nil; return .handled }
            .onKeyPress(.return) {
                guard current(input), let selected else { return .ignored }
                selected.open()
                return .handled
            }
            .onKeyPress(.delete) {
                guard current(input), let actions = selected?.actions,
                      actions.canMove else { return .ignored }
                actions.move()
                return .handled
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    guard current(input) else { return }
                    let tile = tile(at: point)
                    if tile?.id != hovered?.tile.id { hovered = tile.flatMap(target) }
                case .ended: hovered = nil
                }
            }
            .accessibilityLabel("Space by size in \(headline)")
            .accessibilityHint("Open Files for an accessible list of these items.")
    }

    private func current(_ input: Input) -> Bool {
        model.tab == .map && chart?.input == input && disk.inventory?.revision == input.revision
            && model.selectedDisk === disk && !disk.isEjecting && disk.scopeID == input.location.access
            && model.query.scope == input.scope && model.settings.showsHiddenFiles == input.location.hidden
    }

    @ViewBuilder private var footer: some View {
        if let selected, chart?.input.location == location {
            MapSelection(target: selected) { self.selected = nil }
        } else {
            HStack(spacing: 8) {
                Image(systemName: "cursorarrow.click")
                Text("Click to select. Double-click to open. Right-click for actions.")
                Spacer(minLength: 0)
                if model.query.scope > 0, let inventory = disk.inventory(at: revision) {
                    let actions = ItemActions(model, disk, inventory, model.query.scope)
                    Menu("This Folder") {
                        ItemCommands(actions: actions, showsOpen: false)
                    }
                    .fixedSize()
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(Palette.inkSoft)
        }
    }

    private var heading: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(headline)
                .font(.display(14, .semibold))
                .foregroundStyle(Palette.ink)
            Spacer(minLength: 8)
            if let hovered, chart?.input.location == location {
                Text(hovered.name)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.inkSoft)
                    .lineLimit(1)
                Text(ByteText.short(hovered.tile.bytes))
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Palette.ink)
            } else {
                Text(disk.allowsFileChanges
                    ? "Larger boxes use more space."
                    : "Read-only · Larger boxes use more space.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Palette.inkFaint)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 10)
    }

    private var headline: String {
        let scope = Int(model.query.scope)
        guard let inventory = disk.inventory(at: revision), scope >= 0, scope < inventory.count else {
            return "Map"
        }
        let here = ByteText.short(inventory.allocatedSize[scope])
        let name = scope == 0 ? inventory.root.lastPathComponent : inventory.name(of: scope)
        return "\(name) — \(here)"
    }

    nonisolated private static func render(
        _ input: Input, in inventory: Inventory, children: ChildIndex?
    ) async -> Chart? {
        let size = input.size
        guard size.width > 8, size.height > 8, !Task.isCancelled else { return nil }
        let tiles = Treemap.tiles(
            of: input.scope,
            in: inventory,
            children: children ?? ChildIndex(inventory),
            frame: Treemap.Rectangle(left: 0, top: 0, width: size.width, height: size.height),
            includeHidden: input.location.hidden
        )
        guard !Task.isCancelled else { return nil }
        var labels: [Int32: String] = [:]
        for tile in tiles {
            let fileLabel = tile.isLeaf && tile.width > 64 && tile.height > 26
            guard tile.headerHeight > 0 || fileLabel else { continue }
            labels[tile.id] = tile.label(in: inventory)
        }
        return Chart(input: input, tiles: tiles, labels: labels)
    }

    private func refreshed(_ old: MapTarget?, in next: Chart, inventory: Inventory) -> MapTarget? {
        guard let old, chart?.input.location == next.input.location, old.deviceID == inventory.deviceID
        else { return nil }
        let tile = next.tiles.first { tile in
            let node = Int(tile.node)
            guard (old.tile.grouped == 0) == (tile.grouped == 0),
                  inventory.fileID[node] == old.fileID, old.fileID != 0 || tile.node == old.tile.node
            else { return false }
            return inventory.path(of: node) == old.path
        }
        return tile.flatMap(target)
    }

    /// Last match wins: the deepest tile is drawn last and is the one on top.
    private func tile(at point: CGPoint) -> Treemap.Tile? {
        chart?.tiles.last {
            point.x >= $0.left && point.x < $0.left + $0.width
                && point.y >= $0.top && point.y < $0.top + $0.height
        }
    }

    /// One `Canvas`, not a view per tile. A disk of any size produces
    /// thousands of rectangles, and thousands of SwiftUI views is a second of
    /// layout to draw something that is one pass of fills and strokes.
    private func draw(in context: GraphicsContext) {
        guard let chart else { return }
        for tile in chart.tiles {
            let rect = CGRect(x: tile.left, y: tile.top, width: tile.width, height: tile.height)
            let path = Path(roundedRect: rect, cornerRadius: tile.width > 8 ? 3 : 1)
            context.fill(path, with: .color(Palette.surface))
            context.fill(path, with: .color(fill(for: tile)))
            if tile.width > 3, tile.height > 3 {
                context.stroke(path, with: .color(Palette.surface.opacity(0.7)), lineWidth: 1)
            }
            guard let name = chart.labels[tile.id] else { continue }
            if tile.isLeaf {
                label(tile, in: rect, context: context, name: name)
            } else {
                folderLabel(tile, in: rect, context: context, name: name)
            }
        }
        if let tile = selected?.tile {
            let frame = CGRect(x: tile.left, y: tile.top, width: tile.width, height: tile.height)
            let path = Path(roundedRect: frame.insetBy(dx: 1, dy: 1), cornerRadius: 3)
            context.stroke(path, with: .color(Palette.surface), lineWidth: 5)
            context.stroke(path, with: .color(Palette.accent), lineWidth: 2.5)
        }
    }

    private func folderLabel(
        _ tile: Treemap.Tile, in rect: CGRect, context: GraphicsContext, name: String
    ) {
        var icon = context.resolve(Image(systemName: "folder.fill"))
        icon.shading = .color(Palette.accent)
        context.draw(icon, in: CGRect(x: rect.minX + 8, y: rect.minY + 7, width: 14, height: 11))
        let title = context.resolve(
            Text(name)
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.ink)
        )
        let width = rect.width > 176 ? rect.width - 108 : rect.width - 35
        context.draw(title, in: CGRect(x: rect.minX + 28, y: rect.minY + 5, width: width, height: 16))
        if rect.width > 176 {
            let size = context.resolve(
                Text(ByteText.short(tile.bytes)).font(.system(size: 11)).foregroundStyle(Palette.ink)
            )
            context.draw(size, at: CGPoint(x: rect.maxX - 7, y: rect.minY + 12.5), anchor: .trailing)
        }
    }

    private func label(
        _ tile: Treemap.Tile, in rect: CGRect, context: GraphicsContext, name: String
    ) {
        var text = context.resolve(
            Text(name)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Palette.ink)
        )
        text.shading = .color(Palette.ink)
        let box = CGRect(x: rect.minX + 6, y: rect.minY + 6, width: rect.width - 12, height: 15)
        context.draw(text, in: box)
        guard rect.height > 40 else { return }
        let size = context.resolve(
            Text(ByteText.short(tile.bytes))
                .font(.system(size: 11))
                .foregroundStyle(Palette.inkSoft)
        )
        context.draw(size, in: box.offsetBy(dx: 0, dy: 15))
    }

    private func fill(for tile: Treemap.Tile) -> Color {
        if tile.id == selected?.tile.id { return Palette.accent.opacity(0.35) }
        if tile.id == hovered?.tile.id { return Palette.accent.opacity(0.30) }
        if tile.grouped > 0 { return Palette.inkFaint.opacity(0.12) }
        if !tile.isLeaf { return Palette.accent.opacity(0.12) }
        let step = min(Double(tile.depth), 5) / 5
        return Palette.accent.opacity(0.26 - 0.14 * step)
    }
}
