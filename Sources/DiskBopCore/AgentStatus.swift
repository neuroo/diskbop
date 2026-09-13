//
//  AgentStatus.swift
//  DiskBopCore
//

import Foundation

/// What the background agent has, as the app reads it.
///
/// Facts about indexes, and nothing else. Whether the agent is *running* is a
/// separate question with a separate answer — `AgentLock`, which asks the
/// kernel — because a file cannot say "I am still here" without something
/// writing it on a clock, and a clock is a poll.
///
/// So this file is written when something changes and at no other time. A
/// status file whose disk is gone, or whose agent stopped an hour ago, is not
/// a lie: it says what the agent last knew, and the lock says whether there is
/// still an agent.
public struct AgentStatus: Codable, Sendable, Equatable {

    /// Bumped whenever a field changes shape. A file from another version is
    /// discarded rather than reinterpreted, which means the app decides there
    /// is nothing to read and does the work itself — the safe way round.
    public static let schemaVersion = 2

    public var version: Int
    /// Whose it is. Not a liveness check — `AgentLock` is that — but the
    /// number somebody needs when they are looking at Activity Monitor
    /// wondering what this process is.
    public var pid: Int32
    /// When this file was last written, which is when something last changed.
    public var writtenAt: Date
    public var disks: [DiskEntry]

    /// One disk the agent is keeping current.
    ///
    /// An encrypted disk is never here. Its index is names in the clear and
    /// never reaches a file, so there is nothing for a headless process to
    /// keep current and nothing to say about it (rule 6).
    public struct DiskEntry: Codable, Sendable, Equatable {
        public var identity: VolumeIdentity
        /// When the agent last wrote this disk's index out.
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

    // MARK: - The file

    /// `nil` for a file that is missing, unreadable, truncated or written by a
    /// version that packed these fields differently. All four mean the same
    /// thing to the app — there is nothing here to read — so none of them is
    /// an error to report.
    public static func read(from url: URL) -> Self? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let status = try? decoder.decode(Self.self, from: data) else { return nil }
        return status.version == schemaVersion ? status : nil
    }

    /// Written whole, so a reader never sees half a file. Set both date
    /// strategies or every timestamp silently changes meaning between the two
    /// processes.
    public func write(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}
