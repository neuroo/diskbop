//
//  AppModel+Media.swift
//  DiskBop
//
//  The Media tab's data: what is a photo or a video in this location, what
//  macOS already recorded about each one, and the groupings the screen shows.
//  Nothing here opens a file.
//

import Foundation
import DiskBopCore

@MainActor
extension AppModel {

    func cancelMedia(for disk: Disk) {
        disk.mediaGatherer?.cancel()
        disk.mediaGatherer = nil
        disk.isGatheringMedia = false
        disk.mediaGathered = 0
        disk.mediaToGather = 0
        disk.mediaSave?.cancel()
        disk.mediaSave = nil
        disk.mediaRefresh?.cancel()
        disk.mediaRefresh = nil
        if let stop = disk.readToken {
            stop.cancel()
            if readStop === stop { readStop = nil; isReadingDates = false }
            disk.readToken = nil
        }
    }

    /// Asks Spotlight about this disk's scope, once, and files the answers.
    ///
    /// Runs when the tab is first opened for a scope and when the table has
    /// fallen behind the index. There is no standing query: a live one is a
    /// subscription the app would hold all day for an answer nobody asked for.
    func gatherMedia(for disk: Disk) async {
        guard !underMemoryPressure, !disk.isEjecting, !disk.isGatheringMedia,
              !disk.isMap, disk.volume.isMounted, let inventory = disk.inventory,
              let root = disk.accessURL, disk.includes(inventory) else { return }
        let scope = disk.scopeID
        let gatherer = SpotlightGatherer()
        disk.mediaGatherer = gatherer
        disk.isGatheringMedia = true
        disk.mediaGathered = 0
        defer {
            if disk.mediaGatherer === gatherer {
                disk.mediaGatherer = nil
                disk.isGatheringMedia = false
                disk.mediaGathered = 0
                disk.mediaToGather = 0
            }
        }
        let stale = await Self.missingMedia(inventory, in: disk.mediaTable)
        guard !Task.isCancelled, stale > 0, disk.mediaGatherer === gatherer,
              disk.inventory?.generation == inventory.generation else { return }
        disk.mediaToGather = stale
        if disk.hasDiskAccess || inventory.count >= 500_000 {
            await gatherIndexedMedia(for: disk, in: inventory, using: gatherer)
            return
        }
        let records = await withTaskCancellationHandler {
            await gatherer.gather(scope: root) { [weak disk, weak gatherer] count in
                guard disk?.mediaGatherer === gatherer else { return }
                disk?.mediaGathered = count
            }
        } onCancel: { Task { @MainActor in gatherer.cancel() } }
        guard !Task.isCancelled, disk.mediaGatherer === gatherer, !records.isEmpty,
              disk.scopeID == scope, disk.inventory?.generation == inventory.generation else { return }

        let version = disk.mediaRevision
        let table = await Self.absorbing(
            records, into: disk.mediaTable, in: inventory, children: disk.childIndex
        )
        guard !Task.isCancelled, disk.mediaGatherer === gatherer, disk.mediaRevision == version,
              disk.scopeID == scope, disk.inventory?.generation == inventory.generation else { return }
        disk.mediaTable = table
        // Changes to the table trigger the view. Do not start a fresh query
        // for every partially indexed folder when Spotlight returns a subset.
        saveMediaTable(for: disk)
    }

    nonisolated private static func missingMedia(_ index: Inventory, in table: MediaTable) async -> Int {
        var count = 0
        table.visitStale(in: index) { _ in count += 1 }
        return count
    }

    nonisolated private static func absorbing(
        _ records: [SpotlightGatherer.Record],
        into table: MediaTable,
        in index: Inventory,
        children: ChildIndex?
    ) async -> MediaTable {
        var result = table
        result.absorb(records, matching: index, children: children ?? ChildIndex(index))
        return result
    }

    /// Coalesce media updates. Ordinary source, build and log activity never
    /// starts Spotlight or rebuilds an open media grid.
    func refreshMedia(for disk: Disk, changes: [FileChange]) async {
        guard !changes.isEmpty else { return }
        let scope = disk.scopeID
        let paths = await Self.mediaPaths(changes)
        guard scope == disk.scopeID, !paths.isEmpty else { return }
        await updateMedia(for: disk, candidates: paths)
    }

    nonisolated private static func mediaPaths(_ changes: [FileChange]) async -> [String] {
        var paths: [String] = []
        for change in changes {
            if isMedia(change.path) { paths.append(change.path) }
            if let destination = change.movedTo, isMedia(destination) { paths.append(destination) }
        }
        return paths
    }

    nonisolated private static func isMedia(_ path: String) -> Bool {
        let name = String(path.split(separator: "/").last ?? "")
        let kind = FileKindTable.kind(forName: name)
        return kind == .image || kind == .video
    }

    func refreshMedia(for disk: Disk, changed paths: [String]) async {
        await updateMedia(for: disk, candidates: paths.filter(Self.isMedia))
    }

    private func updateMedia(for disk: Disk, candidates: [String]) async {
        guard !disk.isEjecting, !candidates.isEmpty,
              !disk.isMap, disk.volume.isMounted, let inventory = disk.inventory,
              disk.includes(inventory) else { return }
        disk.mediaUpdatedAt = Date()
        // Index-only users need no separate photo queries.
        guard !disk.mediaTable.isEmpty, !disk.isGatheringMedia else { return }
        let scope = disk.scopeID
        let children = disk.childIndex
        let token = ScanToken()
        disk.mediaRefresh?.cancel()
        disk.mediaRefresh = token
        defer { if disk.mediaRefresh === token { disk.mediaRefresh = nil } }
        let records = await Task.detached(priority: .utility) { () -> [SpotlightGatherer.Record] in
            let children = children ?? ChildIndex(inventory)
            let nodes = children.resolve(paths: candidates, in: inventory)
            var found: [SpotlightGatherer.Record] = []
            for path in candidates {
                guard !token.isCancelled else { return [] }
                guard let node = nodes[path], node > 0, inventory.flags(of: Int(node)).isDisjoint(with: [
                    .directory, .dataless, .insidePackage, .removed, .symbolicLink,
                ]) else { continue }
                if let record = SpotlightGatherer.record(forPath: path) { found.append(record) }
            }
            return found
        }.value
        guard !token.isCancelled, disk.scopeID == scope, !records.isEmpty,
              disk.inventory?.generation == inventory.generation else { return }
        let version = disk.mediaRevision
        let table = await Self.absorbing(records, into: disk.mediaTable, in: inventory, children: children)
        guard !token.isCancelled, disk.scopeID == scope, disk.mediaRevision == version,
              disk.inventory?.generation == inventory.generation else { return }
        disk.mediaTable = table
        saveMediaTable(for: disk)
    }

    /// The owner's own mark that they have looked at something.
    func markLookedAt(_ node: Int32, on disk: Disk, at moment: Date? = Date()) {
        guard !disk.isMap, let inventory = disk.inventory, node > 0, node < inventory.count,
              !inventory.flags(of: Int(node)).contains(.removed) else { return }
        let at = Int(node)
        var table = disk.mediaTable
        table.markLookedAt(
            inventory.fileID[at],
            at: moment,
            modified: inventory.modified[at]
        )
        disk.mediaTable = table
        saveMediaTable(for: disk)
    }

    // MARK: - On disk

    func loadMediaTable(for disk: Disk) async {
        guard !disk.volume.isEncrypted, !disk.isMap, !disk.volume.isTemporaryImage,
              disk.mediaTable.isEmpty else { return }
        let scope = disk.scopeID
        let revision = disk.mediaRevision
        guard let table = await Self.savedMedia(for: disk.identity), disk.scopeID == scope,
              disk.mediaRevision == revision, !disk.volume.isEncrypted else { return }
        disk.mediaTable = table
    }

    nonisolated private static func savedMedia(for identity: VolumeIdentity) async -> MediaTable? {
        guard let url = AppSupport.mediaFile(for: identity.rawValue),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return MediaTable(decoding: data)
    }

    /// Never for an encrypted disk: a media table is a list of what is in
    /// somebody's photos, and leaving one behind after the disk locks would
    /// defeat the point of locking it (rule 6).
    func saveMediaTable(for disk: Disk) {
        guard !disk.volume.isEncrypted, !disk.isMap, !disk.volume.isTemporaryImage else { return }
        guard let url = AppSupport.mediaFile(for: disk.identity.rawValue) else { return }
        disk.mediaSave?.cancel()
        let scope = disk.scopeID
        let table = disk.mediaTable
        let revision = disk.mediaRevision
        disk.mediaSave = Task(priority: .background) { [weak disk] in
            guard !Task.isCancelled else { return }
            let pending = await Self.prepareMedia(table, to: url)
            guard !Task.isCancelled, let disk, disk.scopeID == scope, disk.mediaRevision == revision,
                  !disk.volume.isEncrypted else { return }
            try? pending?.commit()
            disk.mediaSave = nil
        }
    }

    nonisolated private static func prepareMedia(
        _ table: MediaTable, to url: URL
    ) async -> InventorySnapshot.Pending? {
        try? InventorySnapshot.prepareData(table.encoded(), for: url)
    }

    /// Dropped when a disk locks, along with everything else about it.
    func dropMediaTable(for disk: Disk) {
        disk.mediaTable = MediaTable()
        cancelMedia(for: disk)
    }
}

/// Where Sift is, and whether the Offload sheet is up.
///
/// One value rather than three properties on the model, because they change
/// together and because a model that holds every screen's cursor becomes a
/// place things are added to rather than a thing anyone can read.
struct SiftState {
    var nodes: [Int32] = []
    var index = 0
    /// Which index these node numbers belong to.
    ///
    /// Sift is a list of node numbers and nothing else, and it was only ever
    /// cleared by pressing Done — so a rescan finishing underneath it left it
    /// pointing at whatever happened to be at those numbers afterwards, and a
    /// compaction that shrank the index left it pointing past the end.
    var generation: UInt64 = 0
    var isOffloading = false
    /// The stacks among those items, so Sift can offer the rest of a burst.
    var stacks: [MediaGrouping.Stack] = []
}

// MARK: - What an event can do

@MainActor
extension AppModel {

    /// "412 of 412 are also on Blue Lacie, last seen 3 June."
    ///
    /// The sentence the whole Reel exists for: it is the fear that stops every
    /// cleanup, answered with a fact about names, sizes and dates, labelled as
    /// one. When nothing matches, nothing is said — absence of a twin is not
    /// evidence of anything (rule 2).
    func elsewhereSentence(for event: MediaEvents.Event, on disk: Disk) -> String? {
        guard let inventory = disk.inventory else { return nil }
        return Self.elsewhere(event, inventory: inventory, disk: disk.identity, index: twinIndex)
    }

    nonisolated static func elsewhere(
        _ event: MediaEvents.Event, inventory: Inventory, disk: VolumeIdentity, index: Twins.Index
    ) -> String? {
        guard index.hasOtherDisk(than: disk) else { return nil }

        /// One other disk, and how much of this event is on it.
        struct Elsewhere {
            var name: String
            var count = 0
            var lastSeen: Date?
        }

        var byDisk: [VolumeIdentity: Elsewhere] = [:]
        for node in event.nodes {
            guard node > 0, node < inventory.count, !Task.isCancelled else { return nil }
            let sightings = index.sightings(of: Int(node), in: inventory, on: disk).filter { $0.disk != disk }
            // One disk counted once per item, however many copies are on it.
            for identity in Set(sightings.map(\.disk)) {
                guard let sighting = sightings.first(where: { $0.disk == identity }) else { continue }
                var counted = byDisk[identity]
                    ?? Elsewhere(name: sighting.diskName, lastSeen: sighting.lastSeen)
                counted.count += 1
                byDisk[identity] = counted
            }
        }

        guard let best = byDisk.values.max(by: { $0.count < $1.count }), best.count >= 1 else {
            return nil
        }
        let seen = best.lastSeen.map {
            ", last seen \($0.formatted(.dateTime.day().month(.wide)))"
        } ?? ""
        if best.count == event.count {
            return "All \(event.count) are also on \(best.name)\(seen)."
        }
        return "\(best.count) of \(event.count) are also on \(best.name)\(seen); "
            + "\(event.count - best.count) are not."
    }

    /// Adds every item in an event to the review list. A button somebody
    /// presses, never something that happens on its own (rule 3).
    func choose(_ nodes: [Int32], on disk: Disk) {
        guard selectedDisk === disk, let inventory = disk.inventory else { return }
        for node in nodes where !review.contains(node: node, in: inventory) {
            review.toggle(node: node, in: inventory)
        }
    }

    /// Opens Sift on these items.
    ///
    /// Not for a disk map or a disk that is not here: there is nothing to
    /// preview, and a screen of grey rectangles is not a feature.
    func sift(_ nodes: [Int32], on disk: Disk, stacks: [MediaGrouping.Stack] = []) {
        guard !nodes.isEmpty, let inventory = disk.inventory, selectedDisk === disk,
              nodes.allSatisfy({ $0 > 0 && $0 < inventory.count }) else { return }
        guard !disk.isEjecting, !disk.isMap, disk.volume.isMounted else { return }
        sift.nodes = nodes
        sift.index = 0
        sift.stacks = stacks
        sift.generation = inventory.generation
    }

    /// Whether Sift can be opened at all on this disk.
    func canSift(_ disk: Disk) -> Bool {
        !disk.isMap && disk.volume.isMounted && disk.inventory != nil
    }

    /// Leaves Sift if the index it was looking at has been renumbered.
    ///
    /// Called wherever an inventory is replaced wholesale. Re-finding each
    /// item by path would be the kinder answer and is not worth it: Sift is a
    /// pass through a handful of photos somebody is in the middle of, and the
    /// honest thing after the disk was rescanned under them is to stop rather
    /// than to carry on showing something else.
    func leaveSiftIfRenumbered(_ disk: Disk) {
        guard !sift.nodes.isEmpty, selectedDisk === disk else { return }
        guard sift.generation != disk.inventory?.generation else { return }
        leaveSift()
    }

    func leaveSift() {
        sift.nodes = []
        sift.index = 0
        sift.stacks = []
    }

    /// Whether there is anywhere to move things to.
    func canOffload(from disk: Disk) -> Bool {
        guard disk.allowsFileChanges, !isTrashing, offloadRun == nil else { return false }
        return disks.contains {
            $0.identity != disk.identity && $0.volume.isMounted && !$0.volume.isReadOnly
                && !$0.isMap
        }
    }

    /// Opens the review sheet with a destination section.
    func offload(_ nodes: [Int32], on disk: Disk) {
        guard canOffload(from: disk) else { return }
        choose(nodes, on: disk)
        sift.isOffloading = true
    }
}

// MARK: - Reading dates from files

@MainActor
extension AppModel {

    /// Runs the opt-in header read over a location's media.
    ///
    /// The only place in the app that opens a photo, and it happens because
    /// somebody pressed a button that said it would.
    /// Opens each chosen file far enough to read the date out of its header.
    ///
    /// One of the three places DiskBop reads a file at all, so which files
    /// it opens has to be exactly the ones somebody pointed at. `items` are
    /// node numbers, and node numbers belong to one state of one index: a
    /// rescan between the sheet being filled in and the button being pressed
    /// would turn them into somebody else's paths. `generation` is what says
    /// they still mean what they meant.
    func readDates(
        for disk: Disk,
        items: [MediaSet.Item],
        generation: UInt64,
        onProgress: @escaping @MainActor (Int) -> Void
    ) async -> HeaderReader.Outcome {
        // A map's paths belong to somebody else's Mac. Nothing here is a
        // file this person has, but the paths are ordinary ones — a
        // `/Users/…/Documents` that exists on both machines resolves perfectly
        // well on this one, to a different person's file. Reading dates opens
        // what it is given, so without this it would open files nobody pointed
        // at. The Reel hides the offer; the guard belongs next to the thing
        // being guarded.
        guard !disk.isEjecting, !disk.isMap, disk.volume.isMounted else { return HeaderReader.Outcome() }
        guard !isReadingDates, let inventory = disk.inventory, disk.includes(inventory),
              inventory.generation == generation else { return HeaderReader.Outcome() }
        let scope = disk.scopeID
        // Registered before anything else, so that losing the disk part-way
        // through stops it: see `DiskWork`.
        let box = diskWork.begin(ScanToken(), on: disk.identity)
        readStop = box
        disk.readToken = box
        isReadingDates = true
        defer {
            if readStop === box { isReadingDates = false; readStop = nil }
            if disk.readToken === box { disk.readToken = nil }
            diskWork.end(box, on: disk.identity)
        }

        let wanted = await Self.wanted(items, in: inventory)
        guard wanted.count == items.count, !box.isCancelled, disk.scopeID == scope else {
            return HeaderReader.Outcome()
        }
        let modified = Dictionary(
            items.map { ($0.fileID, $0.modified) },
            uniquingKeysWith: { first, _ in first }
        )
        let lanes = HeaderReader.parallelism(for: disk.volume.mediaKind)

        let outcome = await HeaderReader.read(
            wanted,
            parallelism: lanes,
            isCancelled: { box.isCancelled },
            onProgress: { [weak disk] done in
                Task { @MainActor in if disk?.readToken === box { onProgress(done) } }
            }
        )
        guard disk.scopeID == scope, disk.readToken === box, disk.inventory?.generation == generation,
              !outcome.reads.isEmpty else { return outcome }
        var table = disk.mediaTable
        table.absorb(outcome.reads, modified: modified)
        disk.mediaTable = table
        saveMediaTable(for: disk)
        return outcome
    }

    nonisolated private static func wanted(
        _ items: [MediaSet.Item], in inventory: Inventory
    ) async -> [HeaderReader.Wanted] {
        items.compactMap { item in
            let node = Int(item.node)
            guard node > 0, node < inventory.count, item.fileID == inventory.fileID[node],
                  item.modified == inventory.modified[node], item.name == inventory.name(of: node),
                  inventory.flags(of: node).isDisjoint(with: [
                      .removed, .directory, .symbolicLink, .insidePackage,
                  ]) else { return nil }
            var value = HeaderReader.Wanted(
                fileID: item.fileID,
                path: inventory.path(of: node),
                isVideo: item.isVideo,
                isCloudOnly: item.isCloudOnly || inventory.flags(of: node).contains(.dataless)
            )
            value.deviceID = inventory.deviceID
            value.modified = item.modified
            return value
        }
    }

    func stopReadingDates() {
        readStop?.cancel()
    }
}
