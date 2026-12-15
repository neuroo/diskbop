//
//  InventoryStorage.swift
//  DiskBopCore
//

import Foundation

/// One entry as a worker produced it: scalars only, so a batch can cross a
/// thread boundary without a single allocation of its own.
struct ScannedEntry: Sendable {
    var nameOffset: UInt32
    var nameLength: UInt16
    var flags: UInt16
    var kind: UInt8
    var fileID: UInt64
    var logicalSize: Int64
    var allocatedSize: Int64
    var modified: Int32
    /// The identity of the bytes, for an entry that shares them with another
    /// name. Zero for everything else, which is almost everything.
    var cloneID: UInt64 = 0
}

/// The result of reading one directory. Names arrive packed into a single
/// blob, which the assembler copies into the inventory's blob in one go.
struct DirectoryBatch: Sendable {
    var node: Int32
    var insidePackage: Bool
    /// The open directory, kept so its subdirectories can be opened relative
    /// to it. `nil` when the read failed, which is also what says the subtree
    /// is missing.
    var handle: DirectoryHandle?
    var nameBytes: ContiguousArray<UInt8>
    var entries: ContiguousArray<ScannedEntry>
    /// Non-zero when the directory could not be read, or could only be read in
    /// part. Its subtree is then missing and the coverage says so.
    var errorCode: Int32
}

/// The inventory while it is being built. Owned by a single assembler thread:
/// workers do the reading, one thread does the appending, so no column is ever
/// written from two places and no lock is taken per entry.
final class InventoryStorage {
    var nameBytes = ContiguousArray<UInt8>()
    var nameOffset = ContiguousArray<UInt32>()
    var nameLength = ContiguousArray<UInt16>()
    var parent = ContiguousArray<Int32>()
    var fileID = ContiguousArray<UInt64>()
    var logicalSize = ContiguousArray<Int64>()
    var allocatedSize = ContiguousArray<Int64>()
    var modified = ContiguousArray<Int32>()
    var flags = ContiguousArray<UInt16>()
    var kind = ContiguousArray<UInt8>()
    var descendants = ContiguousArray<Int32>()

    /// File id to the identity of its bytes, for the entries that share them.
    private(set) var cloneIDs: [UInt64: UInt64] = [:]
    private(set) var unreadable: [Inventory.UnreadableDirectory] = []
    private(set) var directoryCount = 0
    /// Running total, for progress. Not the final figure: that comes from the
    /// rollup, with additional names for shared bytes taken out.
    private(set) var allocatedSoFar: Int64 = 0

    /// Bytes already counted under another name. A hard link is one set of
    /// bytes with several names; counting each name would inflate a folder
    /// total by the whole file every time.
    private var countedLinks = Set<UInt64>()

    var count: Int { parent.count }

    /// Used when an index is read back from a file, where the clone table
    /// arrives whole rather than an entry at a time.
    func adoptClones(_ clones: [UInt64: UInt64]) {
        cloneIDs = clones
    }

    func reserve(_ entries: Int) {
        nameBytes.reserveCapacity(entries * 24)
        nameOffset.reserveCapacity(entries)
        nameLength.reserveCapacity(entries)
        parent.reserveCapacity(entries)
        fileID.reserveCapacity(entries)
        logicalSize.reserveCapacity(entries)
        allocatedSize.reserveCapacity(entries)
        modified.reserveCapacity(entries)
        flags.reserveCapacity(entries)
        kind.reserveCapacity(entries)
        descendants.reserveCapacity(entries)
    }

    /// Node 0. Its name is the volume or folder the user chose, and its size
    /// columns are the totals everything else rolls up into.
    func appendRoot(name: String) {
        precondition(parent.isEmpty, "the root is appended once")
        let bytes = ContiguousArray(name.utf8)
        nameOffset.append(0)
        nameLength.append(UInt16(min(bytes.count, Int(UInt16.max))))
        nameBytes.append(contentsOf: bytes)
        parent.append(-1)
        fileID.append(0)
        logicalSize.append(0)
        allocatedSize.append(0)
        modified.append(Inventory.unknownDate)
        flags.append(Inventory.Flags.directory.rawValue)
        kind.append(FileKind.other.rawValue)
        descendants.append(0)
    }

    /// Appends everything one directory held and returns the subdirectories
    /// that now need reading, already numbered.
    func append(_ batch: DirectoryBatch, limit: Int = .max) -> [Int32] {
        let count = min(limit, batch.entries.count)
        if batch.errorCode != 0, count == batch.entries.count {
            let node = Int(batch.node)
            flags[node] |= Inventory.Flags.unreadable.rawValue
            unreadable.append(.init(node: batch.node, errorCode: batch.errorCode))
        }
        guard count > 0 else { return [] }

        let nameBase = UInt32(nameBytes.count)
        if count == batch.entries.count {
            nameBytes.append(contentsOf: batch.nameBytes)
        } else {
            nameBytes.append(contentsOf: batch.nameBytes.prefix(Int(batch.entries[count].nameOffset)))
        }

        var directories: [Int32] = []
        var inherited = batch.insidePackage ? Inventory.Flags.insidePackage.rawValue : 0
        if flags[Int(batch.node)] & Inventory.Flags.hiddenTree.rawValue != 0 {
            inherited |= Inventory.Flags.insideHidden.rawValue
        }
        for entry in batch.entries.prefix(count) {
            let index = Int32(parent.count)
            var entryFlags = entry.flags | inherited
            var allocated = entry.allocatedSize

            // A second name for bytes already counted keeps its own logical
            // size — it is a real file at a real path — but contributes no
            // storage, so the folder totals stay truthful.
            if entryFlags & Inventory.Flags.hardLinked.rawValue != 0 {
                if !countedLinks.insert(entry.fileID).inserted {
                    entryFlags |= Inventory.Flags.duplicateLink.rawValue
                    allocated = 0
                }
            }

            // Two names for one set of bytes. Unlike a hard link this is not
            // deduplicated: each clone really does occupy its own storage the
            // moment either is edited, so the sizes stay as the filesystem
            // reports them and the app says what is going on instead.
            if entry.cloneID != 0 {
                entryFlags |= Inventory.Flags.sharesStorage.rawValue
                cloneIDs[entry.fileID] = entry.cloneID
            }

            nameOffset.append(nameBase + entry.nameOffset)
            nameLength.append(entry.nameLength)
            parent.append(batch.node)
            fileID.append(entry.fileID)
            logicalSize.append(entry.logicalSize)
            allocatedSize.append(allocated)
            modified.append(entry.modified)
            flags.append(entryFlags)
            kind.append(entry.kind)
            descendants.append(0)

            allocatedSoFar += allocated
            if entryFlags & Inventory.Flags.directory.rawValue != 0 {
                directoryCount += 1
                directories.append(index)
            }
        }
        return directories
    }

    /// Turns per-entry sizes into per-directory totals in one backward pass.
    ///
    /// A child is always numbered after its parent, because a directory is
    /// numbered when its parent's contents are appended, so walking the
    /// columns from the end adds every subtree into its parent exactly once —
    /// no recursion, no stack, and no second visit to a deep tree.
    func rollUp() {
        guard count > 1 else { return }

        // Coverage travels the same way: a directory that could not be read
        // makes every total above it a floor rather than an answer.
        for hole in unreadable {
            var current = Int(parent[Int(hole.node)])
            while current >= 0, flags[current] & Inventory.Flags.incompleteSubtree.rawValue == 0 {
                flags[current] |= Inventory.Flags.incompleteSubtree.rawValue
                current = Int(parent[current])
            }
        }

        // A folder's own timestamp says when something was added to it, which
        // is not how old its contents are. DiskBop gives a folder a *defined*
        // age instead — the newest item inside it — and shows it under that
        // name. The conservative direction is deliberate: the newest date is
        // the one least likely to put a folder wrongly into "older than".
        for index in 0..<count where flags[index] & Inventory.Flags.directory.rawValue != 0 {
            modified[index] = Inventory.unknownDate
        }

        modified.withUnsafeMutableBufferPointer { newest in
            parent.withUnsafeBufferPointer { parents in
                for index in stride(from: parents.count - 1, through: 1, by: -1) {
                    let owner = Int(parents[index])
                    if owner >= 0, newest[index] > newest[owner] { newest[owner] = newest[index] }
                }
            }
        }

        logicalSize.withUnsafeMutableBufferPointer { logical in
            allocatedSize.withUnsafeMutableBufferPointer { allocated in
                descendants.withUnsafeMutableBufferPointer { below in
                    parent.withUnsafeBufferPointer { parents in
                        for index in stride(from: parents.count - 1, through: 1, by: -1) {
                            let owner = Int(parents[index])
                            guard owner >= 0 else { continue }
                            logical[owner] += logical[index]
                            allocated[owner] += allocated[index]
                            below[owner] += below[index] + 1
                        }
                    }
                }
            }
        }
    }

    func name(of node: Int) -> String {
        nameBytes.text(at: Int(nameOffset[node]), length: Int(nameLength[node]))
    }

    /// The name as `openat` wants it: the stored bytes with a terminator. One
    /// small copy per directory, which is nothing beside what building and
    /// re-walking a full path for each one would cost.
    func cName(of node: Int) -> ContiguousArray<CChar> {
        let start = Int(nameOffset[node])
        let length = Int(nameLength[node])
        var name = ContiguousArray<CChar>()
        name.reserveCapacity(length + 1)
        for offset in start..<(start + length) {
            name.append(CChar(bitPattern: nameBytes[offset]))
        }
        name.append(0)
        return name
    }

    /// The columns keep the capacity their last doubling gave them, and that
    /// is deliberate.
    ///
    /// Measured over half a million entries they hold 60 bytes an entry and
    /// occupy 94 — 57% more than the data in them, for the life of the index.
    /// Copying each column into an exactly-sized one does recover most of it:
    /// 94.2 bytes an entry became 80.5. It also made the **process** bigger,
    /// 72.0 MB to 77.4, because the buffers it frees go into the allocator's
    /// cache rather than back to the system, and the system charges for those.
    /// Paying in churn to save in slack is the wrong way round. Measured, not
    /// assumed, and left as it is.
    func finish(root: URL, deviceID: Int32) -> Inventory {
        rollUp()
        return Inventory(storage: self, root: root, deviceID: deviceID, unreadable: unreadable)
    }
}
