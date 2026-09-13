//
//  CapacityLog.swift
//  DiskBopCore
//

import Foundation

/// One remembered capacity reading.
public struct CapacityPoint: Sendable, Equatable {
    public let readAt: Date
    public let available: Int64
    public let total: Int64

    public init(readAt: Date, available: Int64, total: Int64) {
        self.readAt = readAt
        self.available = available
        self.total = total
    }

    public init(_ reading: CapacityReading) {
        self.init(readAt: reading.readAt, available: reading.available, total: reading.total)
    }
}

/// Thirty days of how much room a disk had.
///
/// This is the whole input to the weather. It is deliberately tiny and
/// deliberately *not* driven by a timer of its own: readings are appended when
/// one is taken anyway — the five-minute tick for a watched internal disk, or
/// a mount, an open, or an explicit check for anything else. An app that woke
/// up to record that nothing had changed would be the thing this app exists
/// not to be.
public struct CapacityLog: Sendable, Equatable {

    /// At most one reading per five minutes. A disk plugged and unplugged
    /// repeatedly would otherwise fill the log with a minute of its life.
    public static let thinningInterval: TimeInterval = 300
    public static let retention: TimeInterval = 30 * 86_400

    /// Oldest first.
    public private(set) var points: [CapacityPoint]

    public init(points: [CapacityPoint] = []) {
        self.points = points
    }

    public var isEmpty: Bool { points.isEmpty }
    public var latest: CapacityPoint? { points.last }

    /// Appends a reading unless one was taken too recently. Returns whether
    /// the log changed, so the caller knows whether it is worth writing out.
    @discardableResult
    public mutating func append(_ point: CapacityPoint) -> Bool {
        if let last = points.last {
            guard point.readAt.timeIntervalSince(last.readAt) >= Self.thinningInterval else {
                return false
            }
            // A reading stamped before the last one is a clock that moved, not
            // history. Keeping it would make the fit meaningless.
            guard point.readAt > last.readAt else { return false }
        }
        points.append(point)
        trim(now: point.readAt)
        return true
    }

    public mutating func trim(now: Date) {
        let cutoff = now.addingTimeInterval(-Self.retention)
        guard let first = points.first, first.readAt < cutoff else { return }
        points.removeAll { $0.readAt < cutoff }
    }

    /// The readings inside the window the forecast looks at.
    public func window(days: Double, now: Date) -> [CapacityPoint] {
        let cutoff = now.addingTimeInterval(-days * 86_400)
        return points.filter { $0.readAt >= cutoff }
    }

    // MARK: - On disk

    private static let magic: UInt64 = 0x4442_4F50_4341_5031 // "DBOPCAP1"

    public func encoded() -> Data {
        var data = Data()
        data.reserveCapacity(points.count * 24 + 16)
        withUnsafeBytes(of: Self.magic) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(points.count)) { data.append(contentsOf: $0) }
        for point in points {
            withUnsafeBytes(of: point.readAt.timeIntervalSinceReferenceDate) {
                data.append(contentsOf: $0)
            }
            withUnsafeBytes(of: point.available) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: point.total) { data.append(contentsOf: $0) }
        }
        return data
    }

    /// A log that cannot be read is an empty log, not an error. Losing thirty
    /// days of a graph is a disappointment; refusing to start is a bug.
    public init(decoding data: Data) {
        self.init()
        guard data.count >= 12 else { return }
        let header = data.withUnsafeBytes { bytes -> (UInt64, UInt32) in
            (bytes.loadUnaligned(as: UInt64.self),
             bytes.loadUnaligned(fromByteOffset: 8, as: UInt32.self))
        }
        guard header.0 == Self.magic else { return }
        let count = Int(header.1)
        guard data.count >= 12 + count * 24 else { return }
        points.reserveCapacity(count)
        data.withUnsafeBytes { bytes in
            for index in 0..<count {
                let offset = 12 + index * 24
                points.append(CapacityPoint(
                    readAt: Date(timeIntervalSinceReferenceDate:
                        bytes.loadUnaligned(fromByteOffset: offset, as: Double.self)),
                    available: bytes.loadUnaligned(fromByteOffset: offset + 8, as: Int64.self),
                    total: bytes.loadUnaligned(fromByteOffset: offset + 16, as: Int64.self)
                ))
            }
        }
    }
}
