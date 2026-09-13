//
//  InventoryRefresh.swift
//  DiskBopCore
//

import Foundation

/// What one refresh changed.
public struct RefreshOutcome: Sendable {
    public var added = 0
    public var removed = 0
    public var changed = 0
    public var directoriesRead = 0
    /// Paths that no longer resolve to anything in the index, usually because
    /// a parent was re-read first and dealt with them.
    public var unresolved = 0
    public var allocatedDelta: Int64 = 0
    /// Which folders grew or shrank, by path. Only folders a change landed
    /// directly in appear — this feeds the "Right now" strip, which asks what
    /// is happening rather than where the bytes ended up.
    public var folderDeltas: [String: Int64] = [:]
    public var duration: TimeInterval = 0
    /// What happened, file by file, for the change ring. A full scan reports
    /// none of these: there is no "before" to compare against.
    public var changes: [FileChange] = []

    public var isEmpty: Bool { added == 0 && removed == 0 && changed == 0 }
}

/// An index, the map that walks down it, and what one refresh did to both.
///
/// They travel together because they must not drift apart: a map is a set of
/// node numbers, and node numbers belong to one state of one index. `children`
/// is nil when the refresh renumbered them, and then nothing short of a
/// rebuild would be true.
public struct RefreshedIndex: Sendable {
    public let inventory: Inventory
    public let children: ChildIndex?
    public let outcome: RefreshOutcome

    public init(inventory: Inventory, children: ChildIndex?, outcome: RefreshOutcome) {
        self.inventory = inventory
        self.children = children
        self.outcome = outcome
    }
}

/// Brings an existing inventory up to date by re-reading only the directories
/// that changed.
///
/// This is what makes a watched disk cheap to keep current. A full scan is
/// fast, but it is still work; a thousand files changing in one folder is one
/// directory read and a little arithmetic. Sizes travel up to the ancestors as
/// deltas, so a folder total is never recomputed from its contents.
///
/// Removed entries become tombstones rather than holes in the columns, because
/// otherwise every node index the app is holding — a selection, an open row, a
/// parent pointer — would have to move. `Inventory.compacted()` reclaims them
/// when there are enough to be worth the renumbering, and that renumbering
/// happens here rather than in the callers: it is the one change a `ChildIndex`
/// cannot survive, so the place that does it is the place that hands the map
/// back.
public enum InventoryRefresh {

    /// Brings `inventory` up to date and keeps `children` up to date with it.
    ///
    /// The map goes in and comes back out because a refresh needs one anyway,
    /// and building a second one afterwards for whoever is browsing charged
    /// the same walk twice. It comes back `nil` when the node numbers it
    /// describes have moved, which is the only answer that cannot be wrong.
    public static func apply(
        dirtyPaths: [String],
        to inventory: inout Inventory,
        children: inout ChildIndex?,
        options: ScanOptions = ScanOptions(),
        token: ScanToken = ScanToken(),
        noticedAt: Date = Date(),
        previousCheck: Date? = nil
    ) -> RefreshOutcome {
        let started = DispatchTime.now()
        guard !inventory.isEmpty else { return RefreshOutcome() }

        // A map that does not account for this index belongs to some other
        // state of it — one kept across a compaction, or across a rescan.
        let existing = children.flatMap { $0.accounts(for: inventory) ? $0 : nil }
        let context = Context(
            inventory: inventory, children: existing, options: options, token: token
        )
        context.noticedAt = noticedAt
        context.previousCheck = previousCheck ?? noticedAt
        defer { context.reader.release() }

        for node in context.resolve(dirtyPaths, in: inventory) {
            if token.isCancelled { break }
            refresh(node, in: &inventory, context: context)
        }
        // One pass, not a loop: a follow-up can only be a directory that still
        // exists, and re-reading it cannot reveal another.
        let followUp = context.followUp
        context.followUp.removeAll()
        for node in followUp where !token.isCancelled {
            refresh(node, in: &inventory, context: context)
        }

        var outcome = context.outcome
        outcome.folderDeltas = namedFolderDeltas(context.folderDeltas, in: inventory)
        // A file that left one folder and arrived in another during the same
        // refresh is one event, not two. Somebody looking for it wants to be
        // told where it went, not that it disappeared.
        outcome.changes = ChangeLog.pairingMoves(in: context.changes)
        outcome.directoriesRead = context.statistics.directories

        // Reclaiming the tombstones renumbers every node, which is the one
        // change the map cannot survive — so it happens here, where the map is,
        // and not in a caller who would be left holding a description of where
        // things used to be. Handing back nothing is the only answer that
        // cannot be wrong; whoever needs a map then asks for one.
        if inventory.wantsCompaction {
            inventory = inventory.compacted()
            children = nil
        } else {
            children = context.children.wantsRebuild ? nil : context.children
        }
        outcome.duration = Double(
            DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds
        ) / 1e9
        return outcome
    }

    // MARK: - One directory

    private static func refresh(_ node: Int32, in inventory: inout Inventory, context: Context) {
        // A shallower dirty directory may already have tombstoned this one.
        guard !inventory.flags(of: Int(node)).contains(.removed) else { return }

        let opened = DirectoryHandle.open(path: inventory.path(of: Int(node)))
        guard case .success(let handle) = opened else {
            // **Why it failed decides what happened.** This used to treat any
            // failure as "gone" and tombstone the whole subtree — so a folder
            // whose permissions were taken away between two refreshes was
            // reported as thousands of deleted files, which is exactly the
            // mass deletion the coverage invariant exists to rule out.
            if case .failure(let error) = opened, !Self.meansGone(error.code) {
                inventory.markUnreadable(Int(node), errorCode: error.code)
                return
            }
            // Gone, or no longer a directory — `O_DIRECTORY` fails either way.
            // Everything under it goes, and the folder above it is re-read,
            // because a directory replaced by a file of the same name is a new
            // entry that only the parent's listing can find.
            context.outcome.removed += remove(subtreeAt: Int(node), in: &inventory, context: context)
            let owner = inventory.parent[Int(node)]
            if owner >= 0 { context.followUp.insert(owner) }
            return
        }
        context.buffers.reset()
        let failure = context.reader.fill(
            from: handle, into: &context.buffers, statistics: &context.statistics
        )
        // Opened but not readable: the same silence, recorded rather than
        // skipped. Leaving it unmarked kept the old contents *and* let the
        // index go on claiming it had seen everything.
        guard failure == 0 else {
            inventory.markUnreadable(Int(node), errorCode: failure)
            return
        }
        // It read, so whatever was wrong with it before is not wrong now.
        inventory.markReadable(Int(node))

        var arrived: [String: ScannedEntry] = [:]
        arrived.reserveCapacity(context.buffers.entries.count)
        for entry in context.buffers.entries {
            arrived[name(of: entry, in: context.buffers.names)] = entry
        }

        for child in context.children.children(of: node)
        where !inventory.flags(of: Int(child)).contains(.removed) {
            let childName = inventory.name(of: Int(child))
            guard let entry = arrived.removeValue(forKey: childName) else {
                context.outcome.removed += remove(subtreeAt: Int(child), in: &inventory, context: context)
                continue
            }
            // A name reused for different bytes is a different file, not the
            // same one resized. The identity has to move with it, or a later
            // Trash operation would check the wrong file.
            if entry.fileID != inventory.fileID[Int(child)] {
                context.outcome.removed += remove(subtreeAt: Int(child), in: &inventory, context: context)
                arrived[childName] = entry
                continue
            }
            if update(child: Int(child), to: entry, in: &inventory, context: context) {
                context.outcome.changed += 1
                context.note(.changed, at: Int(child), in: inventory)
            }
        }

        for (childName, entry) in arrived {
            add(entry, named: childName, under: node, in: &inventory, context: context)
        }
    }

    /// Whether an `open` failure means the directory is not there any more, as
    /// opposed to not readable by us.
    ///
    /// `O_DIRECTORY` is what turns "it is a file now" into `ENOTDIR`, and that
    /// is a removal as far as the index is concerned: the parent's next read
    /// finds the file that replaced it. Everything else — permission taken
    /// away, too many open files, a disk that went out from under us — is a
    /// folder this refresh could not see, which is a different fact.
    private static func meansGone(_ code: Int32) -> Bool {
        code == ENOENT || code == ENOTDIR || code == ENAMETOOLONG
    }

    private static func name(of entry: ScannedEntry, in bytes: ContiguousArray<UInt8>) -> String {
        bytes.text(at: Int(entry.nameOffset), length: Int(entry.nameLength))
    }

    /// True when anything the index holds about this entry moved.
    private static func update(
        child: Int,
        to entry: ScannedEntry,
        in inventory: inout Inventory,
        context: Context
    ) -> Bool {
        // A directory's size is its contents, which its own re-read covers,
        // and its date is the newest thing inside it.
        guard !inventory.isDirectory(child) else { return false }

        // What the index knows and a directory listing cannot say. A second
        // name for already-counted bytes carries no allocation, and re-reading
        // it reports the file's real size — so without this the duplicate is
        // promoted to full size, on every refresh, whether or not anything
        // changed.
        let carried = inventory.flags[child]
            & (Inventory.Flags.insidePackage.rawValue | Inventory.Flags.duplicateLink.rawValue)
        let isDuplicate = carried & Inventory.Flags.duplicateLink.rawValue != 0
        let allocated = isDuplicate ? 0 : entry.allocatedSize
        let flags = entry.flags | carried

        // Gaining a second name changes neither a file's size nor its date, so
        // the flags have to be part of what counts as a change — otherwise the
        // original never learns it is now hard-linked, and the second name is
        // added as though the bytes were its own.
        let allocatedDelta = allocated - inventory.allocatedSize[child]
        let logicalDelta = entry.logicalSize - inventory.logicalSize[child]
        let dateMoved = entry.modified != inventory.modified[child]
        let flagsMoved = flags != inventory.flags[child]
        guard allocatedDelta != 0 || logicalDelta != 0 || dateMoved || flagsMoved else {
            return false
        }

        // This name is the one carrying the storage for those bytes, so any
        // other name for them that turns up in this same refresh is a
        // duplicate.
        if !isDuplicate, flags & Inventory.Flags.hardLinked.rawValue != 0 {
            _ = context.storageIsClaimed(for: entry.fileID, in: inventory)
        }

        inventory.allocatedSize[child] = allocated
        inventory.logicalSize[child] = entry.logicalSize
        inventory.modified[child] = entry.modified
        inventory.flags[child] = flags
        // Editing one of two clones separates them, so this has to be able to
        // go away as well as arrive.
        if entry.cloneID != 0 {
            inventory.cloneIDs[entry.fileID] = entry.cloneID
        } else {
            inventory.cloneIDs.removeValue(forKey: entry.fileID)
        }
        carry(
            Delta(logical: logicalDelta, allocated: allocatedDelta, newest: entry.modified),
            from: Int(inventory.parent[child]),
            in: &inventory,
            context: context
        )
        context.outcome.allocatedDelta += allocatedDelta
        return true
    }

    private static func add(
        _ entry: ScannedEntry,
        named childName: String,
        under node: Int32,
        in inventory: inout Inventory,
        context: Context
    ) {
        let owner = inventory.flags(of: Int(node))
        let insidePackage = owner.contains(.insidePackage) || owner.contains(.package)
        var entry = entry
        var flags = Inventory.Flags(rawValue: entry.flags)
        if insidePackage { flags.insert(.insidePackage) }

        // A hard link arriving during a refresh gets the same treatment a full
        // scan gives it: the first name carries the storage, the rest carry
        // their own size and none of the allocation.
        if flags.contains(.hardLinked), context.storageIsClaimed(for: entry.fileID, in: inventory) {
            flags.insert(.duplicateLink)
            entry.allocatedSize = 0
        }

        let index = inventory.appendNode(name: childName, parent: node, entry: entry, flags: flags)
        context.children.add(Int32(index), to: node)
        context.outcome.added += 1
        context.note(.added, at: index, in: inventory)

        guard flags.contains(.directory) else {
            carry(
                Delta(
                    logical: entry.logicalSize,
                    allocated: entry.allocatedSize,
                    newest: entry.modified,
                    descendants: 1
                ),
                from: Int(node),
                in: &inventory,
                context: context
            )
            context.outcome.allocatedDelta += entry.allocatedSize
            return
        }

        graft(
            newFolderAt: index,
            under: node,
            insidePackage: insidePackage || flags.contains(.package),
            in: &inventory,
            context: context
        )
    }

    /// A folder that was not there before can hold anything, so it is scanned
    /// like any other scope and the result is spliced in.
    private static func graft(
        newFolderAt index: Int,
        under node: Int32,
        insidePackage: Bool,
        in inventory: inout Inventory,
        context: Context
    ) {
        let scanned = DirectoryScanner.scan(root: inventory.url(of: index), options: context.options)
        guard case .success(let subtree) = scanned else {
            carry(Delta(descendants: 1), from: Int(node), in: &inventory, context: context)
            return
        }
        let firstGrafted = inventory.count
        let added = inventory.graft(
            subtree.inventory, under: Int32(index), insidePackage: insidePackage
        )
        // The graft is where a refresh adds nodes in bulk, and every one of
        // them has a parent that has to learn about it. Ascending, which is
        // the order a rebuilt map would have put them in.
        for grafted in firstGrafted..<inventory.count {
            context.children.add(Int32(grafted), to: inventory.parent[grafted])
        }
        // Its unreadable folders travel with it, or the index would claim
        // complete coverage of a subtree it could not fully read.
        inventory.adoptHoles(from: subtree.inventory, graftedAt: Int32(index))
        inventory.logicalSize[index] = subtree.inventory.totalLogical
        inventory.allocatedSize[index] = subtree.inventory.totalAllocated
        inventory.descendants[index] = Int32(added)
        inventory.modified[index] = subtree.inventory.isEmpty
            ? Inventory.unknownDate : subtree.inventory.modified[0]
        context.outcome.added += added
        context.outcome.allocatedDelta += subtree.inventory.totalAllocated
        carry(
            Delta(
                logical: subtree.inventory.totalLogical,
                allocated: subtree.inventory.totalAllocated,
                newest: inventory.modified[index],
                descendants: added + 1
            ),
            from: Int(node),
            in: &inventory,
            context: context
        )
    }

    /// Marks a subtree gone and takes what it held off every folder above it.
    private static func remove(
        subtreeAt node: Int,
        in inventory: inout Inventory,
        context: Context
    ) -> Int {
        var stack = [Int32(node)]
        var gone = 0
        var logical: Int64 = 0
        var allocated: Int64 = 0
        // Names that were carrying the storage for bytes something else still
        // points at. Collected here and settled after the walk, because the
        // heir may be inside this same subtree and therefore about to go too.
        var orphanedBytes: [(fileID: UInt64, allocated: Int64)] = []
        while let current = stack.popLast() {
            let index = Int(current)
            let flags = inventory.flags(of: index)
            guard !flags.contains(.removed) else { continue }
            if !inventory.isDirectory(index) {
                logical += inventory.logicalSize[index]
                allocated += inventory.allocatedSize[index]
                if flags.contains(.hardLinked), !flags.contains(.duplicateLink),
                   inventory.allocatedSize[index] > 0 {
                    orphanedBytes.append((inventory.fileID[index], inventory.allocatedSize[index]))
                }
            }
            context.note(.removed, at: index, in: inventory)
            inventory.logicalSize[index] = 0
            inventory.allocatedSize[index] = 0
            inventory.markRemoved(index)
            gone += 1
            stack.append(contentsOf: context.children.children(of: current))
        }
        carry(
            Delta(logical: -logical, allocated: -allocated, descendants: -gone),
            from: Int(inventory.parent[node]),
            in: &inventory,
            context: context
        )
        for orphan in orphanedBytes {
            adopt(orphan.allocated, of: orphan.fileID, in: &inventory, context: context)
        }
        return gone
    }

    /// Hands a hard link's storage to a surviving name for it.
    ///
    /// One name carries the bytes and the rest carry zero, which keeps folder
    /// totals truthful — right up until the carrier is the one that goes. Then
    /// the bytes are still on the disk and nothing in the index is counting
    /// them, and the disk reads as smaller than it is until the next full
    /// scan. The surviving name becomes the carrier.
    private static func adopt(
        _ bytes: Int64,
        of fileID: UInt64,
        in inventory: inout Inventory,
        context: Context
    ) {
        guard let heir = context.survivingName(for: fileID, in: inventory) else { return }
        inventory.allocatedSize[heir] = bytes
        inventory.flags[heir] &= ~Inventory.Flags.duplicateLink.rawValue
        carry(
            Delta(allocated: bytes),
            from: Int(inventory.parent[heir]),
            in: &inventory,
            context: context
        )
    }

    private struct Delta {
        var logical: Int64 = 0
        var allocated: Int64 = 0
        /// A folder's stated age is the newest thing inside it, so a newer
        /// file makes every folder above it newer.
        var newest: Int32 = Inventory.unknownDate
        var descendants = 0
    }
}

// MARK: - Arithmetic

extension InventoryRefresh {

    /// Node numbers become paths once, at the end of a refresh: the hot path
    /// never builds a string, and only the folders something actually landed
    /// in are named at all.
    private static func namedFolderDeltas(
        _ deltas: [Int32: Int64],
        in inventory: Inventory
    ) -> [String: Int64] {
        var named: [String: Int64] = [:]
        for (node, delta) in deltas where !inventory.flags(of: Int(node)).contains(.removed) {
            named[inventory.path(of: Int(node)), default: 0] += delta
        }
        return named
    }

    /// Folder totals are kept, not recomputed: a change travels up one branch
    /// rather than making every ancestor re-add its contents.
    ///
    /// Deleting the newest file in a folder is the one thing this cannot undo
    /// — the folder keeps the date of something no longer there until its next
    /// full scan. That direction is deliberate: a folder that reads newer than
    /// it is stays out of an "older than" filter, where the opposite mistake
    /// would put it in front of someone as a candidate for removal.
    private static func carry(
        _ delta: Delta,
        from parent: Int,
        in inventory: inout Inventory,
        context: Context
    ) {
        if delta.allocated != 0, parent >= 0 {
            context.folderDeltas[Int32(parent), default: 0] += delta.allocated
        }
        var current = parent
        while current >= 0 {
            inventory.logicalSize[current] += delta.logical
            inventory.allocatedSize[current] += delta.allocated
            inventory.descendants[current] += Int32(delta.descendants)
            if delta.newest > inventory.modified[current] {
                inventory.modified[current] = delta.newest
            }
            current = Int(inventory.parent[current])
        }
    }
}

// MARK: - Without a map

extension InventoryRefresh {

    /// For a caller with no map to keep — the tests, and anything that wants
    /// one refresh and nothing after it.
    public static func apply(
        dirtyPaths: [String],
        to inventory: inout Inventory,
        options: ScanOptions = ScanOptions(),
        token: ScanToken = ScanToken(),
        noticedAt: Date = Date(),
        previousCheck: Date? = nil
    ) -> RefreshOutcome {
        var children: ChildIndex?
        return apply(
            dirtyPaths: dirtyPaths,
            to: &inventory,
            children: &children,
            options: options,
            token: token,
            noticedAt: noticedAt,
            previousCheck: previousCheck
        )
    }
}
