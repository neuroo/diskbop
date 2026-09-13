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

    /// Builds the set for the location being browsed, from the index and
    /// whatever the media table holds.
    func mediaSet(for disk: Disk) -> MediaSet {
        guard let inventory = disk.inventory else { return MediaSet(items: []) }
        let children = disk.childIndex ?? ChildIndex(inventory)
        disk.childIndex = children
        return MediaSet.of(
            inventory,
            under: query.scope,
            children: children,
            table: disk.mediaTable
        )
    }

    /// Asks Spotlight about this disk's scope, once, and files the answers.
    ///
    /// Runs when the tab is first opened for a scope and when the table has
    /// fallen behind the index. There is no standing query: a live one is a
    /// subscription the app would hold all day for an answer nobody asked for.
    func gatherMedia(for disk: Disk) async {
        guard !disk.isGatheringMedia, let inventory = disk.inventory else { return }
        guard let scope = disk.accessURL else { return }
        let children = disk.childIndex ?? ChildIndex(inventory)
        disk.childIndex = children

        // Nothing to ask about, or nothing has changed since the last ask.
        let stale = disk.mediaTable.stale(against: inventory)
        guard !stale.isEmpty else { return }

        disk.isGatheringMedia = true
        disk.mediaGathered = 0
        disk.mediaToGather = stale.count
        defer {
            disk.isGatheringMedia = false
            disk.mediaGathered = 0
        }

        let gatherer = SpotlightGatherer()
        disk.mediaGatherer = gatherer
        let records = await gatherer.gather(scope: scope) { [weak disk] count in
            disk?.mediaGathered = count
        }
        disk.mediaGatherer = nil
        guard disk.inventory != nil else { return }

        var table = disk.mediaTable
        table.absorb(records, matching: inventory, children: children)
        disk.mediaTable = table
        saveMediaTable(for: disk)
    }

    /// After a refresh, the handful of media files that changed are looked up
    /// one at a time. Nothing runs when nothing changes.
    func refreshMedia(for disk: Disk, changed paths: [String]) async {
        guard !paths.isEmpty, let inventory = disk.inventory else { return }
        let children = disk.childIndex ?? ChildIndex(inventory)
        let wanted = paths.filter { path in
            guard let node = children.node(for: path, in: inventory) else { return false }
            let kind = inventory.fileKind(of: Int(node))
            return kind == .image || kind == .video
        }
        guard !wanted.isEmpty else { return }

        let records = await Task.detached(priority: .utility) {
            wanted.compactMap { SpotlightGatherer.record(forPath: $0) }
        }.value

        var table = disk.mediaTable
        table.absorb(records, matching: inventory, children: children)
        disk.mediaTable = table
        saveMediaTable(for: disk)
    }

    /// The owner's own mark that they have looked at something.
    func markLookedAt(_ node: Int32, on disk: Disk, at moment: Date? = Date()) {
        guard let inventory = disk.inventory else { return }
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

    func loadMediaTable(for disk: Disk) {
        guard !disk.volume.isEncrypted else { return }
        guard let url = AppSupport.mediaFile(for: disk.identity.rawValue),
              let data = try? Data(contentsOf: url),
              let table = MediaTable(decoding: data) else { return }
        disk.mediaTable = table
    }

    /// Never for an encrypted disk: a media table is a list of what is in
    /// somebody's photos, and leaving one behind after the disk locks would
    /// defeat the point of locking it (rule 6).
    func saveMediaTable(for disk: Disk) {
        guard !disk.volume.isEncrypted, !disk.isMap else { return }
        guard let url = AppSupport.mediaFile(for: disk.identity.rawValue) else { return }
        let data = disk.mediaTable.encoded()
        Task.detached(priority: .background) { try? data.write(to: url, options: .atomic) }
    }

    /// Dropped when a disk locks, along with everything else about it.
    func dropMediaTable(for disk: Disk) {
        disk.mediaTable = MediaTable()
        disk.mediaGatherer?.cancel()
        disk.mediaGatherer = nil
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
        let index = twinIndex
        guard index.diskCount > 1 else { return nil }

        /// One other disk, and how much of this event is on it.
        struct Elsewhere {
            var name: String
            var count = 0
            var lastSeen: Date?
        }

        var byDisk: [VolumeIdentity: Elsewhere] = [:]
        for node in event.nodes {
            let sightings = index.sightings(of: Int(node), in: inventory, on: disk.identity)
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
        guard let inventory = disk.inventory else { return }
        for node in nodes where !review.contains(node: node, in: inventory) {
            review.toggle(node: node, in: inventory)
        }
    }

    /// Opens Sift on these items.
    ///
    /// Not for a disk map or a disk that is not here: there is nothing to
    /// preview, and a screen of grey rectangles is not a feature.
    func sift(_ nodes: [Int32], on disk: Disk, stacks: [MediaGrouping.Stack] = []) {
        guard !nodes.isEmpty, let inventory = disk.inventory else { return }
        guard !disk.isMap, disk.volume.isMounted else { return }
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
        guard !disk.isMap, disk.volume.isMounted else { return false }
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
    /// **One of the three places DiskBop reads a file at all**, so which files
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
        guard let inventory = disk.inventory,
              inventory.generation == generation else { return HeaderReader.Outcome() }
        isReadingDates = true
        defer {
            isReadingDates = false
            readStop = nil
        }

        let wanted = items.map { item in
            HeaderReader.Wanted(
                fileID: item.fileID,
                path: inventory.path(of: Int(item.node)),
                isVideo: item.isVideo,
                isCloudOnly: item.isCloudOnly
            )
        }
        let modified = Dictionary(
            items.map { ($0.fileID, $0.modified) },
            uniquingKeysWith: { first, _ in first }
        )
        let lanes = HeaderReader.parallelism(for: disk.volume.mediaKind)
        let box = ScanToken()
        readStop = box

        let outcome = await HeaderReader.read(
            wanted,
            parallelism: lanes,
            isCancelled: { box.isCancelled },
            onProgress: { done in Task { @MainActor in onProgress(done) } }
        )
        var table = disk.mediaTable
        table.absorb(outcome.reads, modified: modified)
        disk.mediaTable = table
        saveMediaTable(for: disk)
        return outcome
    }

    func stopReadingDates() {
        readStop?.cancel()
    }
}
