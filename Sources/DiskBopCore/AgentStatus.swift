//
//  AgentStatus.swift
//  DiskBopCore
//

import Foundation

/// The agent writes this file only on changes. Use `AgentLock` to check liveness.
public struct AgentStatus: Codable, Sendable, Equatable {
    /// Bump for incompatible changes. The app ignores unknown schemas.
    public static let schemaVersion = 2

    public var version: Int
    public var pid: Int32
    public var writtenAt: Date
    public var disks: [DiskEntry]

    /// Encrypted disks keep their indexes in memory and never appear here.
    public struct DiskEntry: Codable, Sendable, Equatable {
        public var identity: VolumeIdentity
        /// Modification time of the index, including writes by the app.
        public var indexWrittenAt: Date?
        public var entryCount: Int
        public var capacity: CapacityReading?

        public init(
            identity: VolumeIdentity,
            indexWrittenAt: Date? = nil,
            entryCount: Int = 0,
            capacity: CapacityReading? = nil
        ) {
            self.identity = identity
            self.indexWrittenAt = indexWrittenAt
            self.entryCount = entryCount
            self.capacity = capacity
        }

        // The original ISO 8601 field drops fractions of a second. Keep it
        // readable by older apps and preserve the exact Date for new ones.
        private enum CodingKeys: String, CodingKey {
            case identity, indexWrittenAt, indexReferenceSeconds, entryCount, capacity
        }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            identity = try values.decode(VolumeIdentity.self, forKey: .identity)
            if let seconds = try values.decodeIfPresent(TimeInterval.self, forKey: .indexReferenceSeconds) {
                indexWrittenAt = Date(timeIntervalSinceReferenceDate: seconds)
            } else {
                indexWrittenAt = try values.decodeIfPresent(Date.self, forKey: .indexWrittenAt)
            }
            entryCount = try values.decode(Int.self, forKey: .entryCount)
            capacity = try values.decodeIfPresent(CapacityReading.self, forKey: .capacity)
        }

        public func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(identity, forKey: .identity)
            try values.encodeIfPresent(indexWrittenAt, forKey: .indexWrittenAt)
            try values.encodeIfPresent(indexWrittenAt?.timeIntervalSinceReferenceDate,
                                       forKey: .indexReferenceSeconds)
            try values.encode(entryCount, forKey: .entryCount)
            try values.encodeIfPresent(capacity, forKey: .capacity)
        }
    }

    public init(
        version: Int = Self.schemaVersion,
        pid: Int32,
        writtenAt: Date,
        disks: [DiskEntry]
    ) {
        self.version = version
        self.pid = pid
        self.writtenAt = writtenAt
        self.disks = disks
    }

    public func entry(for identity: VolumeIdentity) -> DiskEntry? {
        disks.first { $0.identity == identity }
    }

    /// A missing or unreadable status leaves the app in charge of its watchers.
    public static func read(from url: URL) -> Self? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let status = try? decoder.decode(Self.self, from: data) else { return nil }
        return status.version == schemaVersion ? status : nil
    }

    public func write(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}
