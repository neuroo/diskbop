//
//  EventHistory.swift
//  DiskBopCore
//

import CoreServices
import Foundation

/// A conservative point BEFORE enumeration. Replaying a few events twice
/// is harmless. Moving this marker past an event still queued for refresh
/// could leave the next launch with permanently stale results.
struct EventCursor: Sendable, Equatable {
    let event: UInt64
    let database: String
    let folder: UInt64
    let captured: Date

    /// Only the internal startup volume. A drive that may have been used
    /// elsewhere or was remounted must be checked directly.
    static func capture(_ root: URL) -> Self? {
        var info = stat()
        guard lstat(root.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_ino != 0, info.st_dev != 0,
              let values = try? root.resourceValues(forKeys: [.volumeURLKey, .volumeIsInternalKey]),
              values.volume?.path == "/", values.volumeIsInternal == true,
              let database = FSEventsCopyUUIDForDevice(info.st_dev) else { return nil }
        let event = FSEventsGetCurrentEventId()
        guard event != 0, event < UInt64.max else { return nil }
        return Self(
            event: event,
            database: CFUUIDCreateString(nil, database) as String,
            folder: info.st_ino,
            captured: Date()
        )
    }

    func permitsReplay(now: Self) -> Bool {
        let age = now.captured.timeIntervalSince(captured)
        return age >= 0 && age <= 86_400 && folder == now.folder && database == now.database
            && event > 0 && event <= now.event
    }
}

extension Scan {
    /// The app and helper call this only for whole scopes. Incrementally
    /// grafting a new subdirectory never contacts the event service.
    public static func forWatching(
        root: URL,
        options: ScanOptions = ScanOptions(),
        token: ScanToken = ScanToken(),
        progress: (@Sendable (ScanProgress) -> Void)? = nil
    ) -> Result<ScanResult, ScanFailure> {
        let cursor = EventCursor.capture(root)
        return run(root: root, options: options, token: token, progress: progress).map { result in
            var inventory = result.inventory
            if result.isUsable && inventory.isCompletelyCovered { inventory.eventCursor = cursor }
            return ScanResult(
                inventory: inventory,
                statistics: result.statistics,
                wasCancelled: result.wasCancelled,
                reachedEntryLimit: result.reachedEntryLimit
            )
        }
    }
}

/// File events use physical paths. An inventory keeps the spelling that
/// was granted by the open panel, including aliases like /var.
struct EventPath: Sendable {
    let physical: String
    let granted: String

    init(_ granted: String) {
        self.granted = granted.count > 1 && granted.hasSuffix("/") ? String(granted.dropLast()) : granted
        if let result = realpath(granted, nil) {
            defer { free(result) }
            physical = String(cString: result)
        } else {
            physical = self.granted
        }
    }

    func path(_ event: String, relative: Bool) -> String? {
        var path = relative && !event.hasPrefix("/") ? "/" + event : event
        while path.count > 1 && path.last == "/" { path.removeLast() }
        if path == physical || path == granted { return granted }
        if physical == "/" {
            // The same change can arrive via either spelling on the startup disk.
            let data = "/System/Volumes/Data/"
            if path.hasPrefix(data) { return String(path.dropFirst(data.count - 1)) }
            return path
        }
        if path.hasPrefix(physical + "/") { return granted + path.dropFirst(physical.count) }
        return path.hasPrefix(granted + "/") ? path : nil
    }
}

extension FileWatcher {
    /// The live watcher must already be running. A completed replay gives
    /// directory hints to the normal refresh path. Missing or ambiguous
    /// history, an excessive backlog or a timeout calls for a full scan.
    public static func missedDirectories(in inventory: Inventory) async -> [String]? {
        guard !Task.isCancelled, inventory.isCompletelyCovered, let saved = inventory.eventCursor,
              let current = EventCursor.capture(inventory.root), saved.permitsReplay(now: current)
        else { return nil }
        var info = stat()
        guard lstat(inventory.rootPath, &info) == 0, info.st_dev == inventory.deviceID else { return nil }
        let pair = AsyncStream<FileChanges>.makeStream(bufferingPolicy: .bufferingOldest(128))
        let mapping = EventPath(inventory.rootPath)
        let relative = String(mapping.physical.dropFirst())
        guard let replay = FileWatcher(
            paths: [relative],
            device: inventory.deviceID,
            since: saved.event,
            mapping: mapping,
            handler: { changes in
                if case .dropped = pair.continuation.yield(changes) { pair.continuation.finish() }
            }
        ) else { return nil }
        defer {
            replay.stop()
            pair.continuation.finish()
        }

        return await withTaskGroup(of: [String]?.self) { group in
            group.addTask {
                var folders: Set<String> = []
                for await changes in pair.stream {
                    guard !changes.needsFullReconciliation, !Task.isCancelled else { return nil }
                    folders.formUnion(changes.directories)
                    guard folders.count <= 2_048 else { return nil }
                    if changes.historyDone { return Array(folders) }
                }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(5))
                return nil
            }
            defer { group.cancelAll() }
            guard let first = await group.next() else { return nil }
            return first
        }
    }
}
