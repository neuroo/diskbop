//
//  InventorySnapshot.swift
//  DiskBopCore
//

import Darwin
import Foundation

/// Writes an inventory to a file and reads it back.
///
/// The columns are already the layout you would choose for a file, so the file
/// *is* the columns: a header, then each column's bytes end to end. Reading is
/// a mapped read and one copy per column, which is what makes opening a disk
/// DiskBop has seen before instant rather than a rescan.
///
/// The alternative considered and rejected was a row store with a query
/// language over it. Inserting a million rows costs seconds during the scan,
/// where this costs nothing, and every filter DiskBop offers already runs over
/// whole columns in a few milliseconds — so the query engine would have been
/// paying a per-row price for a service the app does not use.
///
/// Nothing here is a security boundary. The file holds names and sizes in the
/// clear, so an encrypted volume's inventory is never written to one: see
/// `isPersistable`.
public enum InventorySnapshot {

    private static let magic: UInt64 = 0x4442_4F50_4944_5831 // "DBOPIDX1"
    /// Bumped whenever a column changes shape. An older file is discarded and
    /// rescanned rather than reinterpreted, because a column read at the wrong
    /// width is worse than no file at all.
    /// Version 2 added the clone table: the few entries that share their
    /// bytes with another name.
    /// Version 3 adds a pre-scan event ID, local to the live index. Exports
    /// and maps retain version 2 without a volume's event identity.
    private static let formatVersion: UInt32 = 3

    public enum SnapshotError: Error, Equatable {
        case notASnapshot
        case unsupportedVersion(UInt32)
        case corrupt
    }

    // MARK: - Writing

    /// Writes the index straight to the file, a column at a time.
    ///
    /// Not `try encoded(inventory).write(to:)`, which is what this was. That
    /// builds the whole file in memory first — a hundred and thirty megabytes
    /// on a two-million-entry disk — and then frees it, and the index is
    /// written **once a minute** for as long as a disk is watched. The
    /// allocator does not hand those pages back: the app was found holding
    /// **1.7 GB of `MALLOC_LARGE (empty)` across 38 regions, 1.3 GB of it
    /// dirty**, against 375 MB of index it was actually using. Free space the
    /// process is still charged for.
    ///
    /// Streaming it costs one column at a time instead — and nothing at all
    /// for the big ones, which are handed to the file descriptor straight out
    /// of the array they already live in.
    ///
    /// Still atomic: written beside the target and renamed, so a half-written
    /// file is never one somebody opens. `encoded` stays for the disk maps,
    /// which are bytes somebody asked for rather than housekeeping.
    public static func write(_ inventory: Inventory, to url: URL) throws {
        try prepare(inventory, for: url).commit()
    }

    /// Build the large file off-thread. The owner checks that the folder
    /// and inventory are still current immediately before committing it.
    public final class Pending: Sendable {
        private let partial: URL
        private let target: URL

        fileprivate init(partial: URL, target: URL) {
            self.partial = partial
            self.target = target
        }

        public func commit() throws {
            // These are always siblings. POSIX rename handles both a first
            // save and an atomic replacement, and propagates real failures.
            let status = partial.withUnsafeFileSystemRepresentation { source in
                target.withUnsafeFileSystemRepresentation { destination -> Int32 in
                    guard let source, let destination else { return -1 }
                    return Darwin.rename(source, destination)
                }
            }
            if status != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }

        deinit { try? FileManager.default.removeItem(at: partial) }
    }

    /// Small derived files use the same guarded handoff as an index. A
    /// canceled write must never resurrect an index the owner just forgot.
    public static func prepareData(_ data: Data, for url: URL) throws -> Pending {
        let partial = url.deletingLastPathComponent()
            .appending(path: ".\(url.lastPathComponent).\(UUID().uuidString)")
        let pending = Pending(partial: partial, target: url)
        guard FileManager.default.createFile(
            atPath: partial.path(percentEncoded: false),
            contents: data,
            attributes: [.posixPermissions: 0o600]
        ) else { throw SnapshotError.corrupt }
        return pending
    }

    public static func prepare(_ inventory: Inventory, for url: URL) throws -> Pending {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let partial = url.deletingLastPathComponent()
            .appending(path: ".\(url.lastPathComponent).\(UUID().uuidString)")
        guard FileManager.default.createFile(
            atPath: partial.path(percentEncoded: false),
            contents: nil,
            attributes: [.posixPermissions: 0o600]
        ) else { throw SnapshotError.corrupt }

        do {
            let handle = try FileHandle(forWritingTo: partial)
            var checksum = Checksum.Running()

            func emit(_ data: Data) throws {
                checksum.update(data)
                try handle.write(contentsOf: data)
            }
            func emit<T>(_ column: ContiguousArray<T>) throws {
                try column.withUnsafeBytes { bytes in
                    guard let base = bytes.baseAddress, !bytes.isEmpty else { return }
                    checksum.update(bytes)
                    // Borrowed for the length of the write, never copied: this
                    // is the whole reason the file is streamed at all.
                    try handle.write(contentsOf: Data(
                        bytesNoCopy: UnsafeMutableRawPointer(mutating: base),
                        count: bytes.count,
                        deallocator: .none
                    ))
                }
            }

            try emit(header(of: inventory, local: true))
            try emit(inventory.nameBytes)
            try emit(inventory.nameOffset)
            try emit(inventory.nameLength)
            try emit(inventory.parent)
            try emit(inventory.fileID)
            try emit(inventory.logicalSize)
            try emit(inventory.allocatedSize)
            try emit(inventory.modified)
            try emit(inventory.flags)
            try emit(inventory.kind)
            try emit(inventory.descendants)
            try emit(clones(of: inventory))

            var trailer = Data()
            trailer.appendRaw(checksum.finish())
            try handle.write(contentsOf: trailer)
            try handle.close()
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }

        return Pending(partial: partial, target: url)
    }

    /// Everything before the columns. A few hundred bytes.
    private static func header(of inventory: Inventory, local: Bool = false) -> Data {
        var data = Data()
        data.appendRaw(magic)
        let cursor = local ? inventory.eventCursor : nil
        data.appendRaw(cursor == nil ? UInt32(2) : formatVersion)
        data.appendRaw(UInt32(inventory.count))
        data.appendRaw(UInt32(inventory.nameBytes.count))
        data.appendRaw(Int32(inventory.deviceID))
        data.appendString(inventory.root.path(percentEncoded: false))
        if let cursor {
            data.appendRaw(cursor.event)
            data.appendString(cursor.database)
            data.appendRaw(cursor.folder)
            data.appendRaw(cursor.captured.timeIntervalSinceReferenceDate)
        }
        data.appendRaw(UInt32(inventory.unreadable.count))
        for hole in inventory.unreadable {
            data.appendRaw(hole.node)
            data.appendRaw(hole.errorCode)
        }
        return data
    }

    /// Cloned development trees can carry hundreds of thousands of pairs.
    private static func clones(of inventory: Inventory) -> Data {
        var data = Data()
        data.reserveCapacity(4 + 16 * inventory.cloneIDs.count)
        data.appendRaw(UInt32(inventory.cloneIDs.count))
        for (fileID, cloneID) in inventory.cloneIDs {
            data.appendRaw(fileID)
            data.appendRaw(cloneID)
        }
        return data
    }

    /// The same bytes, without a file. A disk map carries these unchanged.
    public static func encoded(_ inventory: Inventory) throws -> Data {
        var data = Data()
        data.reserveCapacity(inventory.memoryFootprint + 4096)
        data.append(header(of: inventory))

        appendColumn(&data, inventory.nameBytes)
        appendColumn(&data, inventory.nameOffset)
        appendColumn(&data, inventory.nameLength)
        appendColumn(&data, inventory.parent)
        appendColumn(&data, inventory.fileID)
        appendColumn(&data, inventory.logicalSize)
        appendColumn(&data, inventory.allocatedSize)
        appendColumn(&data, inventory.modified)
        appendColumn(&data, inventory.flags)
        appendColumn(&data, inventory.kind)
        appendColumn(&data, inventory.descendants)

        data.append(clones(of: inventory))

        // A truncated or half-written file must be rejected, not read as a
        // tree with a missing branch.
        data.appendRaw(data.withUnsafeBytes(Checksum.of))
        return data
    }

    // MARK: - Reading

    public static func read(from url: URL) throws -> Inventory {
        try decoded(try Data(contentsOf: url, options: .mappedIfSafe))
    }

    public static func decoded(_ data: Data) throws -> Inventory {
        guard data.count > 40 else { throw SnapshotError.notASnapshot }
        var cursor = Cursor(data)

        guard try cursor.next(UInt64.self) == magic else { throw SnapshotError.notASnapshot }
        let version = try cursor.next(UInt32.self)
        guard version == 2 || version == formatVersion else {
            throw SnapshotError.unsupportedVersion(version)
        }

        let valid = data.withUnsafeBytes { bytes -> Bool in
            let stored = bytes.loadUnaligned(fromByteOffset: bytes.count - 8, as: UInt64.self)
            return Checksum.of(UnsafeRawBufferPointer(rebasing: bytes.dropLast(8))) == stored
        }
        guard valid else { throw SnapshotError.corrupt }

        let count = Int(try cursor.next(UInt32.self))
        let nameByteCount = Int(try cursor.next(UInt32.self))
        let deviceID = try cursor.next(Int32.self)
        let rootPath = try cursor.nextString()
        let marker = version == 3 ? try EventCursor(
            event: cursor.next(UInt64.self),
            database: cursor.nextString(),
            folder: cursor.next(UInt64.self),
            captured: Date(timeIntervalSinceReferenceDate: cursor.next(Double.self))
        ) : nil

        let unreadable = try holes(in: &cursor, count: count)

        let storage = InventoryStorage()
        storage.nameBytes = try cursor.nextColumn(UInt8.self, count: nameByteCount)
        storage.nameOffset = try cursor.nextColumn(UInt32.self, count: count)
        storage.nameLength = try cursor.nextColumn(UInt16.self, count: count)
        storage.parent = try cursor.nextColumn(Int32.self, count: count)
        storage.fileID = try cursor.nextColumn(UInt64.self, count: count)
        storage.logicalSize = try cursor.nextColumn(Int64.self, count: count)
        storage.allocatedSize = try cursor.nextColumn(Int64.self, count: count)
        storage.modified = try cursor.nextColumn(Int32.self, count: count)
        storage.flags = try cursor.nextColumn(UInt16.self, count: count)
        storage.kind = try cursor.nextColumn(UInt8.self, count: count)
        storage.descendants = try cursor.nextColumn(Int32.self, count: count)

        let clones = Int(try cursor.next(UInt32.self))
        guard clones <= count else { throw SnapshotError.corrupt }
        var cloneIDs: [UInt64: UInt64] = [:]
        cloneIDs.reserveCapacity(clones)
        for _ in 0..<clones {
            cloneIDs[try cursor.next(UInt64.self)] = try cursor.next(UInt64.self)
        }
        storage.adoptClones(cloneIDs)

        var inventory = Inventory(
            storage: storage,
            root: URL(filePath: rootPath),
            deviceID: deviceID,
            unreadable: unreadable
        )
        inventory.eventCursor = marker
        try validate(&inventory)
        return inventory
    }

    private static func holes(in cursor: inout Cursor, count: Int) throws -> [Inventory.UnreadableDirectory] {
        var unreadable: [Inventory.UnreadableDirectory] = []
        let holes = Int(try cursor.next(UInt32.self))
        guard holes <= count else { throw SnapshotError.corrupt }
        unreadable.reserveCapacity(holes)
        for _ in 0..<holes {
            unreadable.append(Inventory.UnreadableDirectory(
                node: try cursor.next(Int32.self),
                errorCode: try cursor.next(Int32.self)
            ))
        }
        return unreadable
    }

    /// One pass over the parent column before anything is allowed to use it.
    ///
    /// The checksum catches a damaged file; it cannot catch a *consistent* file
    /// whose contents are nonsense, and every reader downstream trusts the
    /// shape rather than checking it — a parent pointing forwards makes the
    /// child index trap, and one pointing at itself makes building a path loop
    /// forever. Rejecting the file here turns all of that into a rescan.
    private static func validate(_ inventory: inout Inventory) throws {
        guard !inventory.isEmpty else { return }
        guard inventory.parent[0] == -1 else { throw SnapshotError.corrupt }
        let names = inventory.nameBytes.count
        for node in 0..<inventory.count {
            // Strictly ascending parents are the invariant the whole index
            // rests on: a child is always numbered after its parent.
            if node > 0, inventory.parent[node] < 0 || Int(inventory.parent[node]) >= node {
                throw SnapshotError.corrupt
            }
            // Older version-two snapshots have no inherited hidden bit.
            // Derive it from already validated parents while validating.
            if node > 0,
               inventory.flags[Int(inventory.parent[node])] & Inventory.Flags.hiddenTree.rawValue != 0,
               inventory.flags[node] & Inventory.Flags.insideHidden.rawValue == 0 {
                inventory.flags[node] |= Inventory.Flags.insideHidden.rawValue
            }
            if inventory.flags[node] & Inventory.Flags.removed.rawValue != 0 { inventory.removedCount += 1 }
            if Int(inventory.nameOffset[node]) + Int(inventory.nameLength[node]) > names {
                throw SnapshotError.corrupt
            }
        }
        for hole in inventory.unreadable where hole.node < 0 || Int(hole.node) >= inventory.count {
            throw SnapshotError.corrupt
        }
    }

    // MARK: - Bytes

    private static func appendColumn<T>(_ data: inout Data, _ column: ContiguousArray<T>) {
        column.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            data.append(
                UnsafeBufferPointer(
                    start: UnsafeRawPointer(base).assumingMemoryBound(to: UInt8.self),
                    count: buffer.count * MemoryLayout<T>.stride
                )
            )
        }
    }

    private struct Cursor {
        private let data: Data
        private var offset: Int

        init(_ data: Data) {
            self.data = data
            self.offset = 0
        }

        mutating func next<T>(_ type: T.Type) throws -> T {
            let size = MemoryLayout<T>.size
            guard offset + size <= data.count else { throw SnapshotError.corrupt }
            defer { offset += size }
            let start = offset
            return data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: start, as: type) }
        }

        mutating func nextString() throws -> String {
            let length = Int(try next(UInt32.self))
            guard offset + length <= data.count else { throw SnapshotError.corrupt }
            defer { offset += length }
            let start = offset
            return data.withUnsafeBytes { bytes in
                let slice = UnsafeRawBufferPointer(rebasing: bytes[start..<(start + length)])
                // swiftlint:disable:next optional_data_string_conversion
                return String(decoding: slice, as: UTF8.self)
            }
        }

        mutating func nextColumn<T>(_ type: T.Type, count: Int) throws -> ContiguousArray<T> {
            let bytes = count * MemoryLayout<T>.stride
            guard count >= 0, offset + bytes <= data.count else { throw SnapshotError.corrupt }
            defer { offset += bytes }
            let start = offset
            return data.withUnsafeBytes { buffer in
                let source = UnsafeRawBufferPointer(rebasing: buffer[start..<(start + bytes)])
                return ContiguousArray<T>(unsafeUninitializedCapacity: count) { destination, initialized in
                    if let target = destination.baseAddress, let origin = source.baseAddress, bytes > 0 {
                        UnsafeMutableRawPointer(target).copyMemory(from: origin, byteCount: bytes)
                    }
                    initialized = count
                }
            }
        }
    }
}
