//
//  AppModel+Twins.swift
//  DiskBopKit
//

import DiskBopCore

extension AppModel {
    /// Every disk DiskBop can currently compare against.
    ///
    /// Built lazily, the first time anything asks about twins, and dropped
    /// when an index changes. A disconnected disk takes part through its saved
    /// index; an encrypted one only while it is unlocked.
    var twinIndex: Twins.Index {
        Twins.Index(tables: disks.compactMap(\.twins))
    }

    /// What to say about a row that turns up elsewhere, or `nil`. Costs
    /// nothing until the tables exist, so an ordinary list never pays for it.
    func twinPhrase(for node: Int32) -> String? {
        guard let disk = selectedDisk, disks.contains(where: { $0.twins != nil }),
              let inventory = disk.inventory,
              node > 0, Int(node) < inventory.count else {
            return nil
        }
        return ReviewCheck(
            inventory: inventory,
            children: disk.childIndex,
            identity: disk.identity,
            name: disk.volume.name,
            twins: twinIndex
        ).twinPhrase(for: node)
    }

    func openComparison(_ disk: Disk, against other: VolumeIdentity, wanting rule: FileQuery.Elsewhere) {
        guard disk.identity != other else { return }
        select(.disk(disk.identity))
        tab = .files
        query = FileQuery()
        query.elsewhere = rule
        query.comparisonDisk = other
        runQuery()
    }

    /// The current inventory supplies the lookup keys directly. It needs a
    /// table of its own only when comparing files on the same disk.
    func prepareTwins(
        for rule: FileQuery.Elsewhere, on source: VolumeIdentity, against other: VolumeIdentity? = nil
    ) async -> Twins.Index? {
        let needed = disks.filter { disk in
            guard disk.inventory != nil, rule != .any else { return false }
            if let other { return disk.identity == other && other != source }
            switch rule {
            case .onThisDisk: return disk.identity == source
            case .onAnotherDisk: return disk.identity != source
            case .nowhereElse: return true
            case .any: return false
            }
        }
        // Missing or interrupted comparisons must never classify every file as unique.
        if other != nil && needed.isEmpty { return nil }
        for disk in needed where disk.twins == nil {
            guard !Task.isCancelled, !underMemoryPressure, let inventory = disk.inventory else { return nil }
            let scope = disk.scopeID
            let table = await ComparisonWorker.shared.table(
                of: inventory,
                disk: disk.identity,
                name: disk.volume.name,
                lastSeen: disk.volume.isMounted ? nil : disk.lastSeen
            )
            guard !Task.isCancelled, !underMemoryPressure, let table,
                  disk.inventory?.revision == inventory.revision, disk.scopeID == scope,
                  disks.contains(where: { $0 === disk }) else { return nil }
            disk.twins = table
        }
        let index = Twins.Index(tables: needed.compactMap(\.twins))
        return index.diskCount == needed.count ? index : nil
    }
}
