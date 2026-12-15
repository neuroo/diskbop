//
//  MediaTable.swift
//  DiskBop
//

import Foundation

/// What is known about the photos and videos on one disk, beside the index.
///
/// The index holds names, sizes and dates and nothing else, and that is not
/// enough to answer "what did I shoot in Lisbon" or "what have I not looked at
/// since 2022". This table holds the answers macOS already wrote down when it
/// indexed the disk — the date taken, the camera, the pixel size, the last
/// time something opened the file — keyed by file id, so it survives a refresh
/// renumbering the index.
///
/// Nothing in here comes from inside a file unless the owner pressed the
/// button that says it will: Spotlight recorded these when it indexed the
/// disk, and DiskBop is reading what macOS wrote, not the photo.
public struct MediaTable: Sendable, Equatable {

    /// Where a value came from. A figure DiskBop asked Spotlight for and a
    /// figure it read out of a file's header are both true, and they are not
    /// the same claim.
    public struct Source: OptionSet, Sendable, Equatable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }

        /// Spotlight's record, written when macOS indexed the disk.
        public static let spotlight = Self(rawValue: 1 << 0)
        /// The opt-in header read, which the owner asked for by folder.
        public static let header = Self(rawValue: 1 << 1)
        /// macOS marked it a screen capture.
        public static let screenCapture = Self(rawValue: 1 << 2)
    }

    public struct Entry: Sendable, Equatable {
        /// Seconds since the reference date, or `Inventory.unknownDate`.
        public var taken: Int32 = Inventory.unknownDate
        /// When something last opened it, as far as macOS knows. Absent is
        /// "no record", never "never opened".
        public var lastOpened: Int32 = Inventory.unknownDate
        /// The owner's own mark that they have looked at it and it is
        /// staying. Never a verdict about the file.
        public var lookedAt: Int32 = Inventory.unknownDate
        public var width: Int32 = 0
        public var height: Int32 = 0
        /// Whole seconds. Zero for a photo.
        public var duration: Int32 = 0
        /// Indices into the table's string list, or -1.
        public var camera: Int32 = -1
        public var codec: Int32 = -1
        /// The file's date changed when this entry was written, so a file that
        /// was re-saved invalidates its own row rather than carrying a date
        /// taken from a picture that is no longer there.
        public var modified: Int32 = Inventory.unknownDate
        public var source: Source = []

        public init() {}

        public var hasTaken: Bool { taken != Inventory.unknownDate }
        public var hasOpenRecord: Bool { lastOpened != Inventory.unknownDate }
        public var wasLookedAt: Bool { lookedAt != Inventory.unknownDate }
        public var isScreenCapture: Bool { source.contains(.screenCapture) }

        public var takenDate: Date? {
            hasTaken ? Date(timeIntervalSinceReferenceDate: TimeInterval(taken)) : nil
        }

        public var lastOpenedDate: Date? {
            hasOpenRecord ? Date(timeIntervalSinceReferenceDate: TimeInterval(lastOpened)) : nil
        }
    }

    /// By file id, because node numbers move when the index compacts.
    public private(set) var entries: [UInt64: Entry]
    /// Camera and codec names, held once each.
    public private(set) var strings: [String]
    private var stringIndex: [String: Int32]
    /// When the table was last brought up to date with the index.
    public var gatheredAt: Date?

    public init() {
        entries = [:]
        strings = []
        stringIndex = [:]
        gatheredAt = nil
    }

    public var isEmpty: Bool { entries.isEmpty }
    public var count: Int { entries.count }

    public subscript(fileID: UInt64) -> Entry? { entries[fileID] }

    /// The name behind an index, if there is one.
    public func string(_ index: Int32) -> String? {
        guard index >= 0, Int(index) < strings.count else { return nil }
        return strings[Int(index)]
    }

    public mutating func intern(_ value: String?) -> Int32 {
        guard let value, !value.isEmpty else { return -1 }
        if let existing = stringIndex[value] { return existing }
        let index = Int32(strings.count)
        strings.append(value)
        stringIndex[value] = index
        return index
    }

    public mutating func set(_ entry: Entry, for fileID: UInt64) {
        entries[fileID] = entry
    }

    public mutating func remove(_ fileID: UInt64) {
        entries.removeValue(forKey: fileID)
    }

    /// Marks an item as looked at, or takes the mark away.
    public mutating func markLookedAt(_ fileID: UInt64, at moment: Date?, modified: Int32) {
        var entry = entries[fileID] ?? Entry()
        entry.modified = modified
        entry.lookedAt = moment.map { Inventory.referenceSeconds(fromUnix: Int64($0.timeIntervalSince1970)) }
            ?? Inventory.unknownDate
        entries[fileID] = entry
    }

    /// Whether what is held for a file still describes that file.
    ///
    /// A photo that was re-saved has a new date changed, and everything taken
    /// from the old contents has to be asked for again.
    public func isCurrent(_ fileID: UInt64, modified: Int32) -> Bool {
        currentEntry(fileID, modified: modified) != nil
    }

    func currentEntry(_ fileID: UInt64, modified: Int32) -> Entry? {
        guard let entry = entries[fileID], entry.modified == modified else { return nil }
        return entry
    }

    /// File ids whose rows no longer match the index, so only those have to be
    /// asked about again.
    public func stale(against inventory: Inventory) -> [UInt64] {
        var stale: [UInt64] = []
        visitStale(in: inventory) { node in stale.append(inventory.fileID[node]) }
        return stale
    }

    /// The whole-disk media view visits just the stale media already in
    /// the authorized index, without materializing another list of paths.
    public func visitStale(in inventory: Inventory, token: ScanToken? = nil, _ body: (Int) -> Void) {
        guard !inventory.isEmpty else { return }
        for node in 1..<inventory.count {
            if node & 8191 == 0, Task.isCancelled || token?.isCancelled == true { return }
            let flags = inventory.flags(of: node)
            guard flags.isDisjoint(with: [.removed, .directory, .insidePackage, .symbolicLink])
            else { continue }
            let kind = inventory.fileKind(of: node)
            guard kind == .image || kind == .video else { continue }
            let id = inventory.fileID[node]
            if !isCurrent(id, modified: inventory.modified[node]) { body(node) }
        }
    }
}

// MARK: - On disk

extension MediaTable {

    private static let magic: UInt64 = 0x4442_4F50_4D45_4431 // "DBOPMED1"
    // A file ID, nine 32-bit fields and one byte of flags, without struct padding.
    private static let rowBytes = MemoryLayout<UInt64>.size + 9 * MemoryLayout<Int32>.size + 1

    /// About 48 bytes an item, so a hundred thousand photos is under five
    /// megabytes. Fixed-width fields in one block, the way the index snapshot
    /// is written, because a property list of a hundred thousand dictionaries
    /// is a second of someone's afternoon.
    public func encoded() -> Data {
        var data = Data()
        data.reserveCapacity(entries.count * Self.rowBytes + strings.count * 16 + 64)
        data.appendRaw(Self.magic)
        data.appendRaw(UInt32(1))
        data.appendRaw(gatheredAt?.timeIntervalSinceReferenceDate ?? 0)

        data.appendRaw(UInt32(strings.count))
        for text in strings {
            let bytes = Array(text.utf8)
            data.appendRaw(UInt32(bytes.count))
            data.append(contentsOf: bytes)
        }

        data.appendRaw(UInt32(entries.count))
        for (fileID, entry) in entries {
            data.appendRaw(fileID)
            data.appendRaw(entry.taken)
            data.appendRaw(entry.lastOpened)
            data.appendRaw(entry.lookedAt)
            data.appendRaw(entry.width)
            data.appendRaw(entry.height)
            data.appendRaw(entry.duration)
            data.appendRaw(entry.camera)
            data.appendRaw(entry.codec)
            data.appendRaw(entry.modified)
            data.appendRaw(entry.source.rawValue)
        }
        return data
    }

    /// Reads one back. A table that will not parse is not an error worth
    /// showing anyone: it is asked for again, which costs one Spotlight query.
    public init?(decoding data: Data) {
        var cursor = 0
        func next<T>(_ type: T.Type) -> T? {
            guard cursor + MemoryLayout<T>.size <= data.count else { return nil }
            defer { cursor += MemoryLayout<T>.size }
            let at = cursor
            return data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: type) }
        }

        guard let magic = next(UInt64.self), magic == Self.magic else { return nil }
        guard let version = next(UInt32.self), version == 1 else { return nil }
        guard let gathered = next(Double.self) else { return nil }

        self.init()
        gatheredAt = gathered == 0 ? nil : Date(timeIntervalSinceReferenceDate: gathered)

        guard let stringCount = next(UInt32.self) else { return nil }
        for _ in 0..<Int(stringCount) {
            guard let length = next(UInt32.self), cursor + Int(length) <= data.count else {
                return nil
            }
            let at = cursor
            let text = data.withUnsafeBytes { bytes -> String in
                let slice = UnsafeRawBufferPointer(rebasing: bytes[at..<(at + Int(length))])
                // swiftlint:disable:next optional_data_string_conversion
                return String(decoding: slice, as: UTF8.self)
            }
            cursor += Int(length)
            _ = intern(text)
        }

        // Validate the entire fixed-width block before reserving any space.
        // Borrowing its bytes once avoids a Data access for every field.
        guard let count = next(UInt32.self),
              Int(count) * Self.rowBytes == data.count - cursor else { return nil }
        entries.reserveCapacity(Int(count))
        data.withUnsafeBytes { buffer in
            func read<T>(_ type: T.Type) -> T {
                defer { cursor += MemoryLayout<T>.size }
                return buffer.loadUnaligned(fromByteOffset: cursor, as: type)
            }
            for _ in 0..<count {
                let fileID = read(UInt64.self)
                var entry = Entry()
                entry.taken = read(Int32.self)
                entry.lastOpened = read(Int32.self)
                entry.lookedAt = read(Int32.self)
                entry.width = read(Int32.self)
                entry.height = read(Int32.self)
                entry.duration = read(Int32.self)
                entry.camera = read(Int32.self)
                entry.codec = read(Int32.self)
                entry.modified = read(Int32.self)
                entry.source = Source(rawValue: read(UInt8.self))
                set(entry, for: fileID)
            }
        }
    }
}
