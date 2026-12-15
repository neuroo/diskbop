import SwiftUI
import DiskBopCore

/// Only root children from an already indexed disk. Never wake a volume or
/// read its files while the overview is open.
struct StorageBreakdown: View {
    let model: AppModel
    let disks: [Disk]
    @State private var selected: VolumeIdentity?

    var body: some View {
        if let disk = disks.first(where: { $0.identity == selected }) ?? disks.first,
           let inventory = disk.inventory, !inventory.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Text("Largest items").font(.display(17))
                    if disks.count > 1 {
                        Menu(disk.volume.name) {
                            ForEach(disks) { item in
                                Button(item.volume.name) { selected = item.identity }
                            }
                        }
                        .fixedSize()
                    } else {
                        Text(disk.volume.name).foregroundStyle(Palette.inkSoft)
                    }
                    Spacer()
                    Button("View all") {
                        model.query = FileQuery()
                        model.open(disk: disk)
                        model.query.sort = .largestFirst
                        model.tab = .files
                        model.runQuery()
                    }.buttonStyle(.link)
                }
                LargestItems(model: model, disk: disk, inventory: inventory)
                    .id(disk.identity)
            }
            .padding(.top, 8)
        }
    }
}

private struct LargestItems: View {
    let model: AppModel
    let disk: Disk
    let inventory: Inventory

    @State private var snapshot: (key: String, nodes: [Int32])?
    private var key: String {
        "\(inventory.generation)-\(inventory.count)-\(disk.filesUpdatedAt?.timeIntervalSince1970 ?? 0)"
            + "-\(model.settings.showsHiddenFiles)-\(model.settings.minimumVisibleBytes)"
    }

    var body: some View {
        let version = key
        VStack(alignment: .leading, spacing: 0) {
            if let snapshot, snapshot.key == version {
                if snapshot.nodes.isEmpty {
                    Text("No items match the current visibility settings.").padding(.vertical, 10)
                }
                ForEach(snapshot.nodes, id: \.self) { node in
                    row(node, version: version)
                }
                Text(coverage).font(.system(size: 12)).foregroundStyle(Palette.inkSoft)
                    .padding(.top, 10)
            } else {
                Text("Reading index…").foregroundStyle(Palette.inkSoft)
            }
        }
        .task(id: version) {
            var query = FileQuery()
            query.includeHidden = model.settings.showsHiddenFiles
            query.minimumVisibleBytes = model.settings.minimumVisibleBytes
            let children: ChildIndex
            if let cached = disk.childIndex, cached.accounts(for: inventory) {
                children = cached
            } else {
                // Agent and restored snapshots arrive without the navigation table.
                let built = await ScanService.childIndex(of: inventory)
                guard !Task.isCancelled, let current = disk.inventory,
                      built.accounts(for: current), key == version else { return }
                if disk.childIndex?.accounts(for: current) != true { disk.childIndex = built }
                children = built
            }
            let nodes: [Int32]
            if children.children(of: 0).count <= 2048 {
                nodes = OverviewItems.largest(inventory, children, query)
            } else {
                nodes = await Self.largeRoot(inventory, children, query)
            }
            if !Task.isCancelled { snapshot = (version, nodes) }
        }
    }

    nonisolated static func largeRoot(
        _ inventory: Inventory, _ children: ChildIndex, _ query: FileQuery
    ) async -> [Int32] {
        OverviewItems.largest(inventory, children, query)
    }

    private var coverage: String {
        let total = ByteText.short(inventory.allocatedSize[0])
        let scope = disk.scopeNote ?? inventory.root.path
        return "\(total) indexed  ·  \(scope)"
    }

    private func row(_ node: Int32, version: String) -> some View {
        let index = Int(node)
        let folder = InventoryQuery.isNavigable(node, in: inventory)
        let bytes = inventory.allocatedSize[index]
        let share = Double(bytes) / Double(max(1, inventory.allocatedSize[0]))
        let partial = inventory.flags(of: index).contains(.incompleteSubtree)
        let size = (partial ? "≥ " : "") + ByteText.short(bytes)
        let percent = share > 0 && share < 0.01
            ? "<1%" : share.formatted(.percent.precision(.fractionLength(0)))
        return Button {
            guard version == key, let current = disk.inventory, current.generation == inventory.generation,
                  index < current.count, !current.flags(of: index).contains(.removed) else { return }
            model.query = FileQuery()
            model.open(disk: disk)
            if folder {
                model.open(folder: node)
            } else {
                model.query.sort = .largestFirst
                model.runQuery()
                model.tab = .files
                model.focusedNode = node
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: folder ? "folder.fill" : "doc")
                    .foregroundStyle(folder ? Palette.accent : Palette.inkSoft).frame(width: 20)
                Text(inventory.name(of: index)).lineLimit(1).truncationMode(.middle)
                    .frame(minWidth: 140, maxWidth: 230, alignment: .leading)
                CapacityBar(fraction: share, height: 7)
                Text(percent)
                    .foregroundStyle(Palette.inkSoft).frame(width: 46, alignment: .trailing)
                Text(size).font(.display(13)).frame(width: 100, alignment: .trailing)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Palette.inkFaint)
            }
            .monospacedDigit()
            .padding(.horizontal, 6)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open \(inventory.name(of: index))")
        .contextMenu { ItemCommands(actions: ItemActions(model, disk, inventory, node)) }
    }
}

/// Keep at most five node IDs even for very wide folders. Equal sizes retain browsing order.
enum OverviewItems {
    static func largest(_ inventory: Inventory, _ children: ChildIndex, _ query: FileQuery) -> [Int32] {
        guard !inventory.isEmpty, children.accounts(for: inventory) else { return [] }
        var best: [Int32] = []
        let floor = query.visibilityFloor
        for child in children.children(of: 0) {
            let index = Int(child)
            guard index > 0, index < inventory.count else { continue }
            let flags = inventory.flags(of: index)
            if flags.contains(.removed) || (!query.includeHidden && flags.contains(.hidden)) { continue }
            let size = inventory.allocatedSize[index]
            guard size >= floor else { continue }
            if best.count == 5 {
                if size <= inventory.allocatedSize[Int(best[4])] { continue }
                best.removeLast()
            }
            let position = best.firstIndex { inventory.allocatedSize[Int($0)] < size } ?? best.endIndex
            best.insert(child, at: position)
        }
        return best
    }
}
