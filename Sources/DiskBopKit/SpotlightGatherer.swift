//
//  SpotlightGatherer.swift
//  DiskBop
//

import Foundation
import DiskBopCore

/// What macOS already wrote down about the photos and videos in a scope.
///
/// This does not open a file. Spotlight opened them when it indexed the
/// disk; this asks what it recorded — the date taken, the camera, the pixel
/// size, the last time something opened it. One query per scope, no standing
/// subscription, and after that only the files that actually changed are
/// looked up, one at a time.
@MainActor
final class SpotlightGatherer: NSObject {

    /// What one file's record says, in DiskBop's own terms.
    struct Record: Sendable {
        var path: String
        var taken: Date?
        var lastOpened: Date?
        var width: Int32
        var height: Int32
        var duration: Int32
        var camera: String?
        var codec: String?
        var isScreenCapture: Bool
    }

    nonisolated let stop = ScanToken()
    private var query: NSMetadataQuery?
    private var continuation: CheckedContinuation<[Record], Never>?
    /// How many Spotlight has handed over so far, for the line in the header.
    /// It moves when Spotlight says something, not on a timer.
    private(set) var gathered = 0
    private var onProgress: (@MainActor (Int) -> Void)?

    /// Spotlight's screen-capture mark. It has no constant in the SDK, so it
    /// is named here rather than left out: a screenshot macOS marked is the
    /// most reliable way to know one.
    nonisolated static let screenCaptureKey = "kMDItemIsScreenCapture"

    /// Images or movies, as an OR of equalities.
    ///
    /// Not `kMDItemContentTypeTree IN {…}`, which is the obvious spelling and
    /// **crashes the app**. `NSMetadataQuery` translates its predicate into
    /// Spotlight's own query language when it starts, and an operator it
    /// cannot express makes `generateMetadataDescription` raise an
    /// `NSException` from inside `startQuery()`. Swift cannot catch one, so it
    /// goes straight past every `do`/`catch` here, out through whatever was on
    /// the stack — a SwiftUI layout pass, in the crash that found this — and
    /// into `+[NSApplication _crashOnException:]`.
    ///
    /// The rule that follows is bigger than this predicate: **a query handed
    /// to `NSMetadataQuery` is not checked by the compiler and cannot be
    /// recovered from at runtime.** Build it out of equality and the
    /// documented compound forms, and change it only with
    /// `SpotlightPredicateTests` in front of you — that test starts a real
    /// query on a real temporary folder, which is the only thing that proves
    /// the predicate is one Spotlight will accept.
    nonisolated static var mediaPredicate: NSPredicate {
        NSCompoundPredicate(
            orPredicateWithSubpredicates: ["public.image", "public.movie"].map {
                NSPredicate(format: "%K == %@", kMDItemContentTypeTree as String, $0)
            }
        )
    }

    nonisolated static let attributes: [String] = [
        kMDItemPath as String,
        kMDItemContentCreationDate as String,
        kMDItemLastUsedDate as String,
        kMDItemPixelWidth as String,
        kMDItemPixelHeight as String,
        kMDItemDurationSeconds as String,
        kMDItemAcquisitionModel as String,
        kMDItemCodecs as String,
        screenCaptureKey,
    ]

    /// Everything Spotlight has for one folder tree.
    ///
    /// Returns an empty list when Spotlight has nothing — a disk it has not
    /// indexed, or an external one with indexing turned off — which the header
    /// says out loud rather than leaving the tab looking broken.
    func gather(scope: URL, onProgress: (@MainActor (Int) -> Void)? = nil) async -> [Record] {
        self.onProgress = onProgress
        // A folder that is not there is not a question worth asking, and
        // asking it is how a query on a disk that has just been unplugged
        // ends up hanging.
        guard FileManager.default.fileExists(atPath: scope.path(percentEncoded: false)) else {
            return []
        }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation

            let query = NSMetadataQuery()
            query.searchScopes = [scope]
            query.predicate = Self.mediaPredicate
            query.valueListAttributes = Self.attributes
            query.notificationBatchingInterval = 0.5
            self.query = query

            NotificationCenter.default.addObserver(
                self,
                selector: #selector(finished),
                name: .NSMetadataQueryDidFinishGathering,
                object: query
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(gathering),
                name: .NSMetadataQueryGatheringProgress,
                object: query
            )
            // Spotlight can refuse: an index that is off for this disk, or no
            // run loop to deliver on. Either way the tab says what it knows
            // instead of waiting for an answer that is not coming.
            guard query.start() else {
                self.query = nil
                self.continuation = nil
                continuation.resume(returning: [])
                return
            }
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// Stops a query that is still running. Leaving the tab does this.
    func cancel() {
        stop.cancel()
        query?.stop()
        query = nil
        continuation?.resume(returning: [])
        continuation = nil
    }

    @objc private func gathering(_ notification: Notification) {
        guard let query else { return }
        gathered = query.resultCount
        onProgress?(gathered)
    }

    @objc private func finished(_ notification: Notification) {
        guard let query else { return }
        query.disableUpdates()
        query.stop()
        Task { [weak self] in await self?.collect(query) }
    }

    /// NSMetadataItem stays on the main actor. Let clicks, view dismissal,
    /// and cancellation run between short batches of result extraction.
    private func collect(_ query: NSMetadataQuery) async {
        let count = query.resultCount
        var records: [Record] = []
        records.reserveCapacity(count)
        for index in 0..<count {
            if index.isMultiple(of: 128) {
                await Task.yield()
                guard self.query === query else { return }
            }
            guard let item = query.result(at: index) as? NSMetadataItem else { continue }
            guard let record = Self.record(from: item) else { continue }
            records.append(record)
        }
        guard self.query === query else { return }
        self.query = nil
        continuation?.resume(returning: records)
        continuation = nil
    }

    /// One file, asked about directly. Used after a refresh for the handful of
    /// media files that actually changed, so nothing has to run on a timer.
    nonisolated static func record(forPath path: String) -> Record? {
        guard let item = MDItemCreate(nil, path as CFString) else { return nil }
        func value(_ name: CFString) -> Any? {
            MDItemCopyAttribute(item, name).map { $0 as Any }
        }
        return Record(
            path: path,
            taken: value(kMDItemContentCreationDate) as? Date,
            lastOpened: value(kMDItemLastUsedDate) as? Date,
            width: (value(kMDItemPixelWidth) as? NSNumber)?.int32Value ?? 0,
            height: (value(kMDItemPixelHeight) as? NSNumber)?.int32Value ?? 0,
            duration: (value(kMDItemDurationSeconds) as? NSNumber)?.int32Value ?? 0,
            camera: (value(kMDItemAcquisitionModel) as? [String])?.first
                ?? value(kMDItemAcquisitionModel) as? String,
            codec: (value(kMDItemCodecs) as? [String])?.first,
            isScreenCapture: (value(screenCaptureKey as CFString) as? NSNumber)?.boolValue ?? false
        )
    }

    private static func record(from item: NSMetadataItem) -> Record? {
        guard let path = item.value(forAttribute: kMDItemPath as String) as? String else {
            return nil
        }
        let model = item.value(forAttribute: kMDItemAcquisitionModel as String)
        return Record(
            path: path,
            taken: item.value(forAttribute: kMDItemContentCreationDate as String) as? Date,
            lastOpened: item.value(forAttribute: kMDItemLastUsedDate as String) as? Date,
            width: (item.value(forAttribute: kMDItemPixelWidth as String) as? NSNumber)?
                .int32Value ?? 0,
            height: (item.value(forAttribute: kMDItemPixelHeight as String) as? NSNumber)?
                .int32Value ?? 0,
            duration: (item.value(forAttribute: kMDItemDurationSeconds as String) as? NSNumber)?
                .int32Value ?? 0,
            camera: (model as? [String])?.first ?? model as? String,
            codec: (item.value(forAttribute: kMDItemCodecs as String) as? [String])?.first,
            isScreenCapture: (item.value(forAttribute: screenCaptureKey) as? NSNumber)?
                .boolValue ?? false
        )
    }
}

extension MediaTable {

    /// Files Spotlight's answers into a table, matched to the index by path.
    ///
    /// Paths are the only thing the two have in common: Spotlight does not
    /// deal in file ids and the index does not deal in Spotlight's ids. The
    /// match is done once, here, and everything after it is by file id.
    mutating func absorb(
        _ records: [SpotlightGatherer.Record],
        matching inventory: Inventory,
        children: ChildIndex
    ) {
        let matches = children.resolve(paths: records.map(\.path), in: inventory)
        for record in records {
            guard let node = matches[record.path], node > 0 else { continue }
            let at = Int(node)
            guard inventory.flags(of: at).isDisjoint(with: [
                .removed, .symbolicLink, .directory, .insidePackage, .unreadable,
            ]) else { continue }
            absorb(record, at: at, in: inventory)
        }
        gatheredAt = Date()
    }

    mutating func absorb(_ record: SpotlightGatherer.Record, at: Int, in inventory: Inventory) {
        var entry = self[inventory.fileID[at]] ?? Entry()
        entry.modified = inventory.modified[at]
        entry.source.insert(.spotlight)
        if let taken = record.taken {
            entry.taken = Inventory.referenceSeconds(fromUnix: Int64(taken.timeIntervalSince1970))
        }
        if let opened = record.lastOpened {
            entry.lastOpened = Inventory.referenceSeconds(
                fromUnix: Int64(opened.timeIntervalSince1970)
            )
        }
        entry.width = record.width
        entry.height = record.height
        entry.duration = record.duration
        entry.camera = intern(record.camera)
        entry.codec = intern(record.codec)
        if record.isScreenCapture { entry.source.insert(.screenCapture) }
        set(entry, for: inventory.fileID[at])
    }
}
