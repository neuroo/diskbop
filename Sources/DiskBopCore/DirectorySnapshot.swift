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
/// Identity for joining two snapshots is the **triple** of file id, parent's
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
        Dictionary(folders.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: - On disk

    private static let magic: UInt64 = 0x4442_4F50_4859_5331 // "DBOPHYS1"

    public func encoded() -> Data {
        var data = Data()
        data.reserveCapacity(folders.count * 48 + 128)
        data.appendRaw(Self.magic)
        data.appendRaw(UInt32(1))
        data.appendRaw(takenAt.timeIntervalSinceReferenceDate)
        data.appendRaw(UInt32(isPartial ? 1 : 0))
        data.appendString(rootPath)
        data.appendRaw(UInt32(folders.count))

        var names = Data()
        for folder in folders {
            data.appendRaw(folder.fileID)
            data.appendRaw(folder.parentFileID)
            data.appendRaw(folder.allocatedSize)
            data.appendRaw(folder.logicalSize)
            data.appendRaw(folder.descendants)
            data.appendRaw(folder.flags)
            let bytes = Array(folder.name.utf8)
            data.appendRaw(UInt32(names.count))
            data.appendRaw(UInt16(min(bytes.count, Int(UInt16.max))))
            names.append(contentsOf: bytes)
        }
        data.appendRaw(UInt32(names.count))
        data.append(names)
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
        let partial = next(UInt32.self) == 1
        let pathLength = Int(next(UInt32.self))
        guard cursor + pathLength <= data.count else { return nil }
        // swiftlint:disable:next optional_data_string_conversion
        let path = String(decoding: data[(data.startIndex + cursor)...].prefix(pathLength), as: UTF8.self)
        cursor += pathLength

        let count = Int(next(UInt32.self))
        guard count >= 0, cursor + count * 38 <= data.count else { return nil }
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
        guard cursor + nameBytes <= data.count else { return nil }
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
            guard start + length <= names.count else { return nil }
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
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        var offset = 0
        let words = bytes.count & ~7
        while offset < words {
            hash ^= bytes.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
            hash &*= 0x0000_0100_0000_01b3
            offset += 8
        }
        while offset < bytes.count {
            hash ^= UInt64(bytes[offset])
            hash &*= 0x0000_0100_0000_01b3
            offset += 1
        }
        return hash
    }
}
