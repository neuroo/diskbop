//
//  DiskRecord.swift
//  DiskBopCore
//

import Foundation

/// What is remembered about a disk between launches: enough to show its card
/// before it is plugged in, and the bookmark that gets its folder back.
///
/// Never the file list. An index is names and sizes in the clear, so it lives
/// beside this only for disks that are not encrypted — see `AppModel.saveIndex`.
///
/// It lives here rather than beside `Disk` because the background agent reads
/// the same file to learn what it is meant to keep current, and a second
/// declaration of this shape would be free to drift away from the one the app
/// writes.
public struct DiskRecord: Codable, Sendable {
    public var identity: VolumeIdentity
    public var name: String
    public var subtitle: String
    public var mediaKind: MediaKind
    public var isEncrypted: Bool
    public var capacity: CapacityReading?
    public var lastSeen: Date
    public var filesUpdatedAt: Date?
    public var isWatching: Bool
    /// Optional so a pre-pause record decodes with its original behaviour.
    public enum FileUpdates: String, Codable, Sendable { case paused }
    public var fileUpdates: FileUpdates?
    public var lastFillingFastNotice: Date?
    public var lastLowSpaceNotice: Date?
    public var bookmark: Data?
    public var offloadBookmark: Data?
    public var note: String?
    public var allowances: [String: Int64]?
    public var toolFolders: [String: String]?
    /// Older releases used the default scan ceiling in both processes.
    public var maximumEntries: Int?

    public init(
        identity: VolumeIdentity,
        name: String,
        subtitle: String,
        mediaKind: MediaKind,
        isEncrypted: Bool,
        capacity: CapacityReading?,
        lastSeen: Date,
        filesUpdatedAt: Date?,
        isWatching: Bool,
        bookmark: Data?,
        offloadBookmark: Data?,
        note: String?,
        allowances: [String: Int64]?
    ) {
        self.identity = identity
        self.name = name
        self.subtitle = subtitle
        self.mediaKind = mediaKind
        self.isEncrypted = isEncrypted
        self.capacity = capacity
        self.lastSeen = lastSeen
        self.filesUpdatedAt = filesUpdatedAt
        self.isWatching = isWatching
        self.bookmark = bookmark
        self.offloadBookmark = offloadBookmark
        self.note = note
        self.allowances = allowances
    }

    /// Whether the agent has any business keeping this disk current.
    ///
    /// An encrypted disk is never one of them, whatever else the record says:
    /// its index is names in the clear and never reaches a file, so there is
    /// nothing on disk for a headless process to bring up to date (rule 6).
    /// Without a bookmark there is no way back into the folder either — the
    /// grant is the open panel, and the agent has no window to show one in.
    public var isKeptCurrentInBackground: Bool {
        isWatching && fileUpdates != .paused && !isEncrypted && bookmark != nil
    }

    /// The reader the agent uses. The app writes this file with an ISO-8601
    /// date strategy; setting only one side silently resets every date.
    public static func read(from url: URL) -> [Self] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([Self].self, from: data)) ?? []
    }
}
