//
//  ReviewCheck.swift
//  DiskBopKit
//

import DiskBopCore

/// A snapshot for the last review. A file's node number can change on each
/// rescan. Reuse it only when the exact path still agrees, resolve the rest
/// in a batch and check file identities again when moving to the Trash.
struct ReviewCheck: Sendable {
    let inventory: Inventory
    let children: ChildIndex?
    let identity: VolumeIdentity
    let name: String
    let twins: Twins.Index?

    struct Result: Sendable {
        var cautions: [String: [Caution]] = [:]
        var changed: Set<String> = []
        var mentionsCopy = false
        var sharing: Set<String> = []
    }

    func run(_ items: [ReviewSelection.Item]) async -> Result {
        let nodes = resolve(items)
        let sharing = otherCopies(of: nodes)
        var result = Result()
        for item in items where item.node >= 0 {
            if Task.isCancelled { return Result() }
            guard let node = nodes[item.path], matches(item, node: Int(node)) else {
                result.changed.insert(item.path)
                result.cautions[item.path] = [
                    Caution("Item changed or missing. Remove it and check again.", .warning)
                ]
                continue
            }
            var said = Cautions.about(Int(node), in: inventory)
            if let other = sharing[storageID(Int(node))] {
                result.sharing.insert(item.path)
                let name = inventory.name(of: Int(other))
                let message = "Shares storage with \(name). Moving it may free less space than shown."
                said.append(Caution(message, .warning))
            }
            if let twin = twinPhrase(for: node) {
                said.append(Caution(twin))
                result.mentionsCopy = true
            }
            if !said.isEmpty {
                result.cautions[item.path] = said.filter { $0.weight == .warning }
                    + said.filter { $0.weight == .note }
            }
        }
        return result
    }

    private func matches(_ item: ReviewSelection.Item, node: Int) -> Bool {
        guard node > 0, node < inventory.count, item.deviceID == inventory.deviceID,
              item.fileID == inventory.fileID[node], item.modified == inventory.modified[node],
              item.isDirectory == inventory.isDirectory(node) else { return false }
        if item.isDirectory { return item.allocated == inventory.allocatedSize[node] }
        return item.logical == inventory.logicalSize[node]
    }

    private func resolve(_ items: [ReviewSelection.Item]) -> [String: Int32] {
        var found: [String: Int32] = [:]
        var missing: [String] = []
        for item in items where item.node > 0 {
            let at = Int(item.node)
            if at < inventory.count, !inventory.flags(of: at).contains(.removed),
               item.fileID == inventory.fileID[at],
               inventory.path(of: at).utf8.elementsEqual(item.path.utf8) {
                found[item.path] = item.node
            } else {
                missing.append(item.path)
            }
        }
        if !missing.isEmpty, !Task.isCancelled {
            let map = children.flatMap { $0.accounts(for: inventory) ? $0 : nil } ?? ChildIndex(inventory)
            found.merge(map.resolve(paths: missing, in: inventory)) { first, _ in first }
        }
        return found
    }

    private func storageID(_ node: Int) -> UInt64 {
        let own = inventory.fileID[node]
        return inventory.cloneIDs[own] ?? own
    }

    /// Keep a single example of a surviving copy for each selected identity.
    /// Memory is proportional to the selection, including on clone-heavy disks.
    private func otherCopies(of nodes: [String: Int32]) -> [UInt64: Int32] {
        guard !inventory.cloneIDs.isEmpty || nodes.values.contains(where: {
            inventory.flags(of: Int($0)).contains(.hardLinked)
        }) else { return [:] }
        let selected = Set(nodes.values)
        var wanted = Set<UInt64>()
        for node in selected where !inventory.isDirectory(Int(node)) {
            let key = storageID(Int(node))
            if key != 0 { wanted.insert(key) }
        }
        guard !wanted.isEmpty else { return [:] }
        var found: [UInt64: Int32] = [:]
        for other in 1..<inventory.count {
            if other & 8191 == 0, Task.isCancelled { return [:] }
            let key = storageID(other)
            guard wanted.contains(key), !inventory.isDirectory(other),
                  !inventory.flags(of: other).contains(.removed) else { continue }
            var ancestor = Int32(other)
            while ancestor > 0 && !selected.contains(ancestor) {
                ancestor = inventory.parent[Int(ancestor)]
            }
            guard ancestor == 0 else { continue }
            found[key] = Int32(other)
            wanted.remove(key)
            if wanted.isEmpty { break }
        }
        return found
    }

    func twinPhrase(for node: Int32) -> String? {
        guard let twins else { return nil }
        let sightings = twins.sightings(of: Int(node), in: inventory, on: identity)
        let here = sightings.first { $0.disk == identity }
        let folder = here.map { sighting -> String in
            guard sighting.node > 0, Int(sighting.node) < inventory.count else { return name }
            let parent = Int(inventory.parent[Int(sighting.node)])
            guard parent > 0 else { return name }
            return inventory.path(of: parent).split(separator: "/").suffix(2).joined(separator: "/")
        }
        return Twins.phrase(for: sightings, on: identity, folder: folder)
    }
}
