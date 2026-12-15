//
//  DirectorySnapshot.swift
//  DiskBopCore
//

import Foundation

/// One day's worth of "how big was every folder".
///
/// Directories and packages only. Files are 90% of a tree and their sizes roll
/// up into the folders above them, so keeping folders alone is what makes a
/// daily record affordable: about 31 bytes a folder, measured at 9.6% of
/// entries on a real tree — 9 MB for three million entries rather than 170 MB.
///
/// Identity for joining two snapshots is the triple of file id, parent's
/// file id and name, never the file id alone: macOS reuses ids, and a reused
/// id joined blindly reports a folder that was replaced as one that changed.
public struct DirectorySnapshot: Sendable, Equatable {

    /// One fixed-width record on disk, before its name is spliced back in.
    private struct Record {
        var fileID: UInt64
        var parentFileID: UInt64
        var allocatedSize: Int64
        var logicalSize: Int64
        var descendants: Int32
        var flags: UInt16
        var nameOffset: UInt32
        var nameLength: UInt16
    }

    public struct Folder: Sendable, Equatable {
        public let fileID: UInt64
        public let parentFileID: UInt64
        public let name: String
        public let allocatedSize: Int64
        public let logicalSize: Int64
        public let descendants: Int32
        public let flags: UInt16

        public var isPackage: Bool {
            Inventory.Flags(rawValue: flags).contains(.package)
        }

        /// What two snapshots are joined on.
        public var key: Key { Key(fileID: fileID, parentFileID: parentFileID, name: name) }
    }

    public struct Key: Hashable, Sendable {
        public let fileID: UInt64
        public let parentFileID: UInt64
        public let name: String
    }

    public let takenAt: Date
    public let rootPath: String
    /// True when some folder could not be read, so every total is a floor.
    public let isPartial: Bool
    public let folders: [Folder]

    public init(takenAt: Date, rootPath: String, isPartial: Bool, folders: [Folder]) {
        self.takenAt = takenAt
        self.rootPath = rootPath
        self.isPartial = isPartial
        self.folders = folders
    }

    /// Takes the folders out of a live index.
    public init(of inventory: Inventory, takenAt: Date = Date()) {
        var folders: [Folder] = []
        folders.reserveCapacity(max(inventory.count / 8, 16))
        for node in 0..<inventory.count {
            let flags = inventory.flags(of: node)
            guard flags.contains(.directory), !flags.contains(.removed) else { continue }
            let parent = Int(inventory.parent[node])
            folders.append(Folder(
                fileID: inventory.fileID[node],
                parentFileID: parent >= 0 ? inventory.fileID[parent] : 0,
                name: node == 0 ? "" : inventory.name(of: node),
                allocatedSize: inventory.allocatedSize[node],
                logicalSize: inventory.logicalSize[node],
                descendants: inventory.descendants[node],
                flags: inventory.flags[node]
            ))
        }
        self.init(
            takenAt: takenAt,
            rootPath: inventory.rootPath,
            isPartial: !inventory.isCompletelyCovered,
            folders: folders
        )
    }

    /// What the root held when this was taken. The first folder is the root,
    /// which is how the snapshot is built.
    public var totalAllocated: Int64 { folders.first?.allocatedSize ?? 0 }

    public var byKey: [Key: Folder] {
        Dictionary(folders.lazy.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: - On disk

    private static let magic: UInt64 = 0x4442_4F50_4859_5331 // "DBOPHYS1"

    public func encoded() -> Data {
        var data = Data()
        // The v1 layout has 44 fixed bytes, a UTF-8 root path, 44 bytes per
        // record and one names section. Write both sections into the same allocation.
        let namesSize = folders.reduce(0) { $0 + $1.name.utf8.count }
        data.reserveCapacity(44 + rootPath.utf8.count + folders.count * 44 + namesSize)
        data.appendRaw(Self.magic)
        data.appendRaw(UInt32(1))
        data.appendRaw(takenAt.timeIntervalSinceReferenceDate)
        data.appendRaw(UInt32(isPartial ? 1 : 0))
        data.appendString(rootPath)
        data.appendRaw(UInt32(folders.count))

        var nameOffset = 0
        for folder in folders {
            data.appendRaw(folder.fileID)
            data.appendRaw(folder.parentFileID)
            data.appendRaw(folder.allocatedSize)
            data.appendRaw(folder.logicalSize)
            data.appendRaw(folder.descendants)
            data.appendRaw(folder.flags)
            let length = folder.name.utf8.count
            data.appendRaw(UInt32(nameOffset))
            data.appendRaw(UInt16(clamping: length))
            nameOffset += length
        }
        data.appendRaw(UInt32(nameOffset))
        for folder in folders {
            let bytes = folder.name.utf8
            if bytes.withContiguousStorageIfAvailable({ data.append($0) }) == nil {
                data.append(contentsOf: bytes)
            }
        }
        data.appendRaw(data.withUnsafeBytes(Checksum.of))
        return data
    }

    public init?(decoding data: Data) {
        guard data.count > 40 else { return nil }
        let valid = data.withUnsafeBytes { bytes -> Bool in
            let stored = bytes.loadUnaligned(fromByteOffset: bytes.count - 8, as: UInt64.self)
            return Checksum.of(UnsafeRawBufferPointer(rebasing: bytes.dropLast(8))) == stored
        }
        guard valid else { return nil }

        var cursor = 0
        func next<T>(_ type: T.Type) -> T {
            defer { cursor += MemoryLayout<T>.size }
            return data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: cursor, as: type) }
        }
        guard next(UInt64.self) == Self.magic, next(UInt32.self) == 1 else { return nil }

        let taken = Date(timeIntervalSinceReferenceDate: next(Double.self))
        guard taken.timeIntervalSinceReferenceDate.isFinite else { return nil }
        let partial = next(UInt32.self) == 1
        let pathLength = Int(next(UInt32.self))
        guard cursor + pathLength + 16 <= data.count else { return nil }
        // swiftlint:disable:next optional_data_string_conversion
        let path = String(decoding: data[(data.startIndex + cursor)...].prefix(pathLength), as: UTF8.self)
        cursor += pathLength

        let count = Int(next(UInt32.self))
        // The encoded folder is 44 bytes. Leave room for the name-length
        // field and checksum even when an older file contains no folders.
        guard cursor + count * 44 + 12 <= data.count else { return nil }
        var records: [Record] = []
        records.reserveCapacity(count)
        for _ in 0..<count {
            records.append(Record(
                fileID: next(UInt64.self),
                parentFileID: next(UInt64.self),
                allocatedSize: next(Int64.self),
                logicalSize: next(Int64.self),
                descendants: next(Int32.self),
                flags: next(UInt16.self),
                nameOffset: next(UInt32.self),
                nameLength: next(UInt16.self)
            ))
        }
        let nameBytes = Int(next(UInt32.self))
        guard cursor + nameBytes + 8 == data.count else { return nil }
        let names = Array(data[(data.startIndex + cursor)...].prefix(nameBytes))

        guard let folders = Self.folders(from: records, names: names) else { return nil }
        self.init(takenAt: taken, rootPath: path, isPartial: partial, folders: folders)
    }

    private static func folders(from records: [Record], names: [UInt8]) -> [Folder]? {
        var folders: [Folder] = []
        folders.reserveCapacity(records.count)
        for record in records {
            let start = Int(record.nameOffset)
            let length = Int(record.nameLength)
            guard record.allocatedSize >= 0, record.logicalSize >= 0,
                  record.descendants >= 0, start + length <= names.count else { return nil }
            folders.append(Folder(
                fileID: record.fileID,
                parentFileID: record.parentFileID,
                // swiftlint:disable:next optional_data_string_conversion
                name: String(decoding: names[start..<(start + length)], as: UTF8.self),
                allocatedSize: record.allocatedSize,
                logicalSize: record.logicalSize,
                descendants: record.descendants,
                flags: record.flags
            ))
        }
        return folders
    }
}

/// FNV-1a, eight bytes at a time. Shared by the index and the snapshots so
/// there is one answer to "was this file written whole".
enum Checksum {
    static func of(_ bytes: UnsafeRawBufferPointer) -> UInt64 {
        var running = Running()
        running.update(bytes)
        return running.finish()
    }

    /// The same sum, over bytes that arrive a piece at a time.
    ///
    /// Byte for byte the same answer as `of`, which is the whole point: it
    /// lets a file be written straight to disk instead of being built in
    /// memory first, without making every index already on disk unreadable.
    /// The eight-byte grouping runs across the whole stream, so a piece that
    /// does not end on a boundary leaves its tail in `carry` for the next one.
    struct Running {
        private var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        private var carry: UInt64 = 0
        private var carried = 0

        mutating func update(_ bytes: UnsafeRawBufferPointer) {
            var offset = 0
            if carried > 0 {
                while carried < 8, offset < bytes.count {
                    carry |= UInt64(bytes[offset]) << (8 * carried)
                    carried += 1
                    offset += 1
                }
                guard carried == 8 else { return }
                mix(carry)
                carry = 0
                carried = 0
            }
            let words = (bytes.count - offset) & ~7
            let end = offset + words
            while offset < end {
                mix(bytes.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
                offset += 8
            }
            while offset < bytes.count {
                carry |= UInt64(bytes[offset]) << (8 * carried)
                carried += 1
                offset += 1
            }
        }

        mutating func update(_ data: Data) {
            data.withUnsafeBytes { update($0) }
        }

        /// The bytes that never made a whole word go through one at a time,
        /// which is what `of` does with the tail of a buffer.
        func finish() -> UInt64 {
            var hash = self.hash
            for index in 0..<carried {
                hash ^= UInt64(UInt8(truncatingIfNeeded: carry >> (8 * index)))
                hash &*= 0x0000_0100_0000_01b3
            }
            return hash
        }

        private mutating func mix(_ word: UInt64) {
            hash ^= word
            hash &*= 0x0000_0100_0000_01b3
        }
    }
}
