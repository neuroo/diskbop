//
//  ChangeLog.swift
//  DiskBopCore
//

import Foundation

/// One thing DiskBop watched happen to one file.
///
/// The times are deliberately a *pair*. `noticedAt` is when DiskBop looked and
/// saw the difference; `previousCheck` is when it had last looked. The change
/// happened somewhere between them, and the app says so rather than implying a
/// precision it does not have.
public struct FileChange: Sendable, Equatable, Identifiable {

    public enum Operation: UInt8, Sendable, Equatable {
        case added
        case removed
        case changed
        case moved
        /// Moved to the Trash by DiskBop itself, at someone's request. Worth
        /// telling apart from a file that merely vanished.
        case trashed
    }

    public let noticedAt: Date
    public let previousCheck: Date
    public internal(set) var operation: Operation
    public let fileID: UInt64
    public let parentFileID: UInt64
    /// Copied at the time of writing, because the index compacts tombstones
    /// away and the name would be gone when someone asks about it.
    public let name: String
    public let path: String
    public let allocatedSize: Int64
    public let modified: Int32
    /// Where it went, for a move: the path it arrived at. A move is one event
    /// with two halves, and this is the other half.
    public var movedTo: String?

    public var id: String { "\(noticedAt.timeIntervalSinceReferenceDate)-\(fileID)-\(name)" }

    public init(
        noticedAt: Date,
        previousCheck: Date,
        operation: Operation,
        fileID: UInt64,
        parentFileID: UInt64,
        name: String,
        path: String,
        allocatedSize: Int64,
        modified: Int32,
        movedTo: String? = nil
    ) {
        self.noticedAt = noticedAt
        self.previousCheck = previousCheck
        self.operation = operation
        self.fileID = fileID
        self.parentFileID = parentFileID
        self.name = name
        self.path = path
        self.allocatedSize = allocatedSize
        self.modified = modified
        self.movedTo = movedTo
    }

    /// "gone since Thu 3:12 pm", with the range it could fall in on hover.

    public var noticedPhrase: String {
        noticedAt.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    public var rangePhrase: String {
        "last seen at \(previousCheck.formatted(.dateTime.hour().minute()))"
    }
}

/// A week of what happened, oldest first.
///
/// Append-only and bounded twice over: seven days, or two million records,
/// whichever comes first. It is testimony, not an audit log — everything read
/// out of it is labelled *that DiskBop noticed*, because the app was not
/// running for some of the week and says so.
public struct ChangeLog: Sendable, Equatable {

    public static let retention: TimeInterval = 7 * 86_400
    public static let maximumRecords = 2_000_000

    public private(set) var records: [FileChange]

    public init(records: [FileChange] = []) {
        self.records = records
    }

    public var isEmpty: Bool { records.isEmpty }

    /// Adds what a refresh saw, and says whether anything old had to go.
    ///
    /// The answer matters: a log that only grew can be **appended** to on
    /// disk, and one that lost its head has to be written out again. Rewriting
    /// it every time is what this returns a value to avoid — at two hundred
    /// thousand records the file is 25 MB, and a busy disk produces changes
    /// every few seconds.
    @discardableResult
    public mutating func append(
        contentsOf changes: [FileChange],
        now: Date = Date()
    ) -> Bool {
        guard !changes.isEmpty else { return false }
        records.append(contentsOf: changes)
        return trim(now: now)
    }

    /// Drops what is older than a week, and anything over the cap. Returns
    /// whether it dropped anything.
    @discardableResult
    public mutating func trim(now: Date) -> Bool {
        var trimmed = false
        let cutoff = now.addingTimeInterval(-Self.retention)
        if records.first.map({ $0.noticedAt < cutoff }) == true {
            let before = records.count
            records.removeAll { $0.noticedAt < cutoff }
            trimmed = records.count != before
        }
        if records.count > Self.maximumRecords {
            records.removeFirst(records.count - Self.maximumRecords)
            trimmed = true
        }
        return trimmed
    }

    /// Pairs a removal with an arrival of the same file in the same refresh.
    ///
    /// The filesystem does not report moves; it reports a name that went and a
    /// name that came. Within one refresh the file id is the same, so the two
    /// halves can be recognised — and a person who moved a folder full of
    /// video should be told where it went rather than that it vanished.
    public static func pairingMoves(in changes: [FileChange]) -> [FileChange] {
        let arrivals = Dictionary(
            changes.filter { $0.operation == .added }.map { ($0.fileID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        guard !arrivals.isEmpty else { return changes }

        var paired: [FileChange] = []
        var consumed: Set<UInt64> = []
        for change in changes where change.operation == .removed {
            guard let arrival = arrivals[change.fileID], arrival.path != change.path else {
                continue
            }
            var moved = change
            moved.operation = .moved
            moved.movedTo = arrival.path
            paired.append(moved)
            consumed.insert(change.fileID)
        }
        guard !consumed.isEmpty else { return changes }

        // Both halves of a pair are replaced by the one move.
        let rest = changes.filter { change in
            switch change.operation {
            case .added, .removed: !consumed.contains(change.fileID)
            default: true
            }
        }
        return rest + paired
    }

    /// What went away, newest first. A move is included and says where it
    /// went: "where did it go" is the same question.
    public func disappeared(under path: String? = nil) -> [FileChange] {
        records
            .filter {
                $0.operation == .removed || $0.operation == .trashed || $0.operation == .moved
            }
            .filter { record in
                guard let path else { return true }
                return record.path.hasPrefix(path + "/") || record.path == path
            }
            .sorted { $0.noticedAt > $1.noticedAt }
    }

    /// What has grown or arrived in the last few minutes, for the "right now"
    /// strip. Empty almost always, which is the point.
    public func recent(within seconds: TimeInterval, now: Date = Date()) -> [FileChange] {
        let cutoff = now.addingTimeInterval(-seconds)
        return records.filter { $0.noticedAt >= cutoff }
    }

    // MARK: - On disk

    /// Version 3 drops the record count from the header, which is what lets
    /// the file be appended to rather than written out again: records are
    /// self-delimiting, so the end of the file is the end of the log. An older
    /// file is simply not read — a week of testimony is worth less than a
    /// wrong one.
    private static let magic: UInt64 = 0x4442_4F50_434C_4733 // "DBOPCLG3"

    /// The whole log, header and all. Written when it has to be: the first
    /// time, and whenever the head was trimmed away.
    public func encoded() -> Data {
        var data = Data()
        data.appendRaw(Self.magic)
        data.append(Self.encoded(records))
        return data
    }

    /// Just these records, to go on the end of a file that already exists.
    public static func encoded(_ records: [FileChange]) -> Data {
        var data = Data()
        data.reserveCapacity(records.count * 160)
        for record in records {
            data.appendRaw(record.noticedAt.timeIntervalSinceReferenceDate)
            data.appendRaw(record.previousCheck.timeIntervalSinceReferenceDate)
            data.appendRaw(record.operation.rawValue)
            data.appendRaw(record.fileID)
            data.appendRaw(record.parentFileID)
            data.appendRaw(record.allocatedSize)
            data.appendRaw(record.modified)
            data.appendString(record.name)
            data.appendString(record.path)
            data.appendString(record.movedTo ?? "")
        }
        return data
    }

    /// An unreadable log is an empty one. Losing a week of testimony is a
    /// disappointment; refusing to start is a bug.
    public init(decoding data: Data) {
        self.init()
        guard data.count >= 12 else { return }
        var cursor = 0
        func next<T>(_ type: T.Type) -> T? {
            guard cursor + MemoryLayout<T>.size <= data.count else { return nil }
            defer { cursor += MemoryLayout<T>.size }
            let at = cursor
            return data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: type) }
        }
        func nextString() -> String? {
            guard let length = next(UInt32.self), cursor + Int(length) <= data.count else {
                return nil
            }
            defer { cursor += Int(length) }
            let at = cursor
            return data.withUnsafeBytes { bytes in
                let slice = UnsafeRawBufferPointer(rebasing: bytes[at..<(at + Int(length))])
                // swiftlint:disable:next optional_data_string_conversion
                return String(decoding: slice, as: UTF8.self)
            }
        }
        guard next(UInt64.self) == Self.magic else { return }

        // Until the bytes run out, not until a count says so: the count is
        // what an appended file cannot keep truthful without rewriting its
        // header, and the records say where they end.
        var found: [FileChange] = []
        found.reserveCapacity(data.count / 160)
        while cursor < data.count {
            guard let noticed = next(Double.self), let previous = next(Double.self),
                  let raw = next(UInt8.self), let operation = FileChange.Operation(rawValue: raw),
                  let fileID = next(UInt64.self), let parentID = next(UInt64.self),
                  let size = next(Int64.self), let modified = next(Int32.self),
                  let name = nextString(), let path = nextString(),
                  let movedTo = nextString() else { break }
            found.append(FileChange(
                noticedAt: Date(timeIntervalSinceReferenceDate: noticed),
                previousCheck: Date(timeIntervalSinceReferenceDate: previous),
                operation: operation,
                fileID: fileID,
                parentFileID: parentID,
                name: name,
                path: path,
                allocatedSize: size,
                modified: modified,
                movedTo: movedTo.isEmpty ? nil : movedTo
            ))
        }
        records = found
    }
}
