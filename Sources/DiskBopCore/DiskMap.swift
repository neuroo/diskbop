//
//  DiskMap.swift
//  DiskBopCore
//

import Foundation

/// A disk's file list, packaged so someone else can look through it.
///
/// The "helping a relative" case: they save a map, it travels by whatever
/// means the two people already use, and it opens on your Mac as a disk you
/// can browse, filter and search — but never move anything on, because it is
/// not there.
///
/// It is the index snapshot, unchanged, inside an envelope. **It never
/// contains a bookmark or a device id**, and a test proves that by searching
/// the bytes: a map is a list of names and sizes, not a key to someone's Mac.
public struct DiskMap: Sendable {

    private static let magic: UInt64 = 0x4442_4F50_4D41_5031 // "DBOPMAP1"

    public struct Envelope: Sendable, Equatable {
        /// Whose Mac it came from, as they typed it.
        public let from: String
        public let savedAt: Date
        public let diskName: String
        public let total: Int64
        public let available: Int64
        /// What was authorised, so the map never implies whole-disk coverage.
        public let scopePath: String
        public let unreadableCount: Int

        public init(
            from: String,
            savedAt: Date,
            diskName: String,
            total: Int64,
            available: Int64,
            scopePath: String,
            unreadableCount: Int
        ) {
            self.from = from
            self.savedAt = savedAt
            self.diskName = diskName
            self.total = total
            self.available = available
            self.scopePath = scopePath
            self.unreadableCount = unreadableCount
        }

        /// "This map is 34 days old. The disk has probably changed since."
        public func agePhrase(now: Date = Date()) -> String? {
            let days = Int(now.timeIntervalSince(savedAt) / 86_400)
            guard days > 30 else { return nil }
            return "This map is \(days) days old. The disk has probably changed since."
        }
    }

    public let envelope: Envelope
    public let inventory: Inventory

    public init(envelope: Envelope, inventory: Inventory) {
        self.envelope = envelope
        self.inventory = inventory
    }

    // MARK: - Writing

    public func encoded() throws -> Data {
        var data = Data()
        data.appendRaw(Self.magic)
        data.appendRaw(UInt32(1))
        data.appendString(envelope.from)
        data.appendRaw(envelope.savedAt.timeIntervalSinceReferenceDate)
        data.appendString(envelope.diskName)
        data.appendRaw(envelope.total)
        data.appendRaw(envelope.available)
        data.appendString(envelope.scopePath)
        data.appendRaw(UInt32(envelope.unreadableCount))

        let index = try InventorySnapshot.encoded(inventory)
        data.appendRaw(UInt32(index.count))
        data.append(index)
        return data
    }

    public enum MapError: Error, Equatable {
        case notADiskMap
        case unsupportedVersion(UInt32)
        case damaged
    }

    public init(decoding data: Data) throws {
        var cursor = 0
        func next<T>(_ type: T.Type) throws -> T {
            guard cursor + MemoryLayout<T>.size <= data.count else { throw MapError.damaged }
            defer { cursor += MemoryLayout<T>.size }
            let at = cursor
            return data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: type) }
        }
        func nextString() throws -> String {
            let length = Int(try next(UInt32.self))
            guard cursor + length <= data.count else { throw MapError.damaged }
            defer { cursor += length }
            let at = cursor
            return data.withUnsafeBytes { bytes in
                let slice = UnsafeRawBufferPointer(rebasing: bytes[at..<(at + length)])
                // swiftlint:disable:next optional_data_string_conversion
                return String(decoding: slice, as: UTF8.self)
            }
        }

        guard data.count > 32, try next(UInt64.self) == Self.magic else {
            throw MapError.notADiskMap
        }
        let version = try next(UInt32.self)
        guard version == 1 else { throw MapError.unsupportedVersion(version) }

        envelope = Envelope(
            from: try nextString(),
            savedAt: Date(timeIntervalSinceReferenceDate: try next(Double.self)),
            diskName: try nextString(),
            total: try next(Int64.self),
            available: try next(Int64.self),
            scopePath: try nextString(),
            unreadableCount: Int(try next(UInt32.self))
        )
        let length = Int(try next(UInt32.self))
        guard cursor + length <= data.count else { throw MapError.damaged }
        inventory = try InventorySnapshot.decoded(
            data.subdata(in: (data.startIndex + cursor)..<(data.startIndex + cursor + length))
        )
    }
}

/// A list of items someone flagged in a map, to send back.
///
/// Plain text on purpose: it crosses between two Macs by whatever means the
/// people already use, and it has to be readable by a human who opens it in
/// anything. Nothing in it moves a file — it is a list of what to look at.
public enum FlaggedList {

    public static func text(
        items: [(path: String, size: Int64)],
        mapName: String,
        from: String,
        now: Date = Date()
    ) -> String {
        var lines = [
            "Items flagged in DiskBop by \(from) on "
                + "\(now.formatted(date: .abbreviated, time: .omitted)) "
                + "from the disk map '\(mapName)'. Nothing has been moved. "
                + "Open this in DiskBop on the Mac the map came from.",
            "",
        ]
        for item in items {
            lines.append("\(item.path)\t\(ByteText.short(item.size))")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public struct Entry: Sendable, Equatable, Identifiable {
        public let path: String
        /// What the size said when the list was written, read back from the
        /// words. It is only as precise as the line it came from, which is
        /// why `hasChanged` allows for that.
        public let size: Int64

        public var id: String { path }

        public var name: String {
            path.split(separator: "/").last.map(String.init) ?? path
        }

        /// Whether a size now is far enough from the one on the list to call
        /// it changed.
        ///
        /// The list carries a size in words — "8.2 GiB" — so a difference
        /// smaller than that wording can express is not evidence of anything.
        public func hasChanged(from now: Int64) -> Bool {
            abs(now - size) > max(1024, Int64(Double(size) * 0.05))
        }
    }

    /// Reads one back. Unparseable lines are skipped rather than failing the
    /// file: a list that mostly works is more use than none.
    public static func entries(from text: String) -> [Entry] {
        text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2, parts[0].hasPrefix("/") else { return nil }
            return Entry(path: String(parts[0]), size: bytes(fromWords: parts[1]))
        }
    }

    /// "8.2 GiB" back to a number of bytes.
    ///
    /// Written on one Mac and read on another, so the decimal separator can be
    /// either one. A line that makes no sense is worth zero rather than
    /// throwing the whole list away.
    static func bytes(fromWords words: some StringProtocol) -> Int64 {
        let pieces = words.split(separator: " ")
        guard let first = pieces.first else { return 0 }
        let digits = first.replacingOccurrences(of: ",", with: ".")
            .replacingOccurrences(of: "\u{202F}", with: "")
            .replacingOccurrences(of: "\u{00A0}", with: "")
        guard let value = Double(digits) else { return 0 }
        let unit = pieces.count > 1 ? String(pieces[1]) : "bytes"
        let scales = ["bytes": 1.0, "KiB": 1024, "MiB": 1_048_576,
                      "GiB": 1_073_741_824, "TiB": 1_099_511_627_776,
                      "PiB": 1_125_899_906_842_624]
        return Int64(value * (scales[unit] ?? 1))
    }
}
