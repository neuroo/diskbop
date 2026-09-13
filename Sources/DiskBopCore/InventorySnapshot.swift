//
//  InventorySnapshot.swift
//  DiskBopCore
//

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
    private static let formatVersion: UInt32 = 2

    public enum SnapshotError: Error, Equatable {
        case notASnapshot
        case unsupportedVersion(UInt32)
        case corrupt
    }

    // MARK: - Writing

    public static func write(_ inventory: Inventory, to url: URL) throws {
        let data = try encoded(inventory)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
    }

    /// The same bytes, without a file. A disk map carries these unchanged.
    public static func encoded(_ inventory: Inventory) throws -> Data {
        var data = Data()
        data.reserveCapacity(inventory.memoryFootprint + 4096)

        data.appendRaw(magic)
        data.appendRaw(formatVersion)
        data.appendRaw(UInt32(inventory.count))
        data.appendRaw(UInt32(inventory.nameBytes.count))
        data.appendRaw(Int32(inventory.deviceID))
        data.appendString(inventory.root.path(percentEncoded: false))

        data.appendRaw(UInt32(inventory.unreadable.count))
        for hole in inventory.unreadable {
            data.appendRaw(hole.node)
            data.appendRaw(hole.errorCode)
        }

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

        // Almost always empty, and a fixed eight bytes a pair when it is not.
        data.appendRaw(UInt32(inventory.cloneIDs.count))
        for (fileID, cloneID) in inventory.cloneIDs {
            data.appendRaw(fileID)
            data.appendRaw(cloneID)
        }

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
        guard version == formatVersion else { throw SnapshotError.unsupportedVersion(version) }

        let valid = data.withUnsafeBytes { bytes -> Bool in
            let stored = bytes.loadUnaligned(fromByteOffset: bytes.count - 8, as: UInt64.self)
            return Checksum.of(UnsafeRawBufferPointer(rebasing: bytes.dropLast(8))) == stored
        }
        guard valid else { throw SnapshotError.corrupt }

        let count = Int(try cursor.next(UInt32.self))
        let nameByteCount = Int(try cursor.next(UInt32.self))
        let deviceID = try cursor.next(Int32.self)
        let rootPath = try cursor.nextString()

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

        let inventory = Inventory(
            storage: storage,
            root: URL(filePath: rootPath),
            deviceID: deviceID,
            unreadable: unreadable
        )
        try validate(inventory)
        return inventory
    }

    /// One pass over the parent column before anything is allowed to use it.
    ///
    /// The checksum catches a damaged file; it cannot catch a *consistent* file
    /// whose contents are nonsense, and every reader downstream trusts the
    /// shape rather than checking it — a parent pointing forwards makes the
    /// child index trap, and one pointing at itself makes building a path loop
    /// forever. Rejecting the file here turns all of that into a rescan.
    private static func validate(_ inventory: Inventory) throws {
        guard !inventory.isEmpty else { return }
        guard inventory.parent[0] == -1 else { throw SnapshotError.corrupt }
        let names = inventory.nameBytes.count
        for node in 0..<inventory.count {
            // Strictly ascending parents are the invariant the whole index
            // rests on: a child is always numbered after its parent.
            if node > 0, inventory.parent[node] < 0 || Int(inventory.parent[node]) >= node {
                throw SnapshotError.corrupt
            }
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
