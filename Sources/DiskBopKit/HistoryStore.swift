//
//  HistoryStore.swift
//  DiskBop
//

import Foundation
import DiskBopCore

/// Everything DiskBop remembers about a disk over time, and where it lives.
///
/// ```
/// Application Support/DiskBop/History/<identity>/
///   capacity.log        thirty days of readings
///   days/2026-09-12.hst one directory snapshot per retained day
///   changes.log         the file-level change ring
///   pins.json
/// ```
///
/// Nothing here is ever written for an encrypted disk. A history is a list
/// of folder names and sizes over time; leaving one behind after the disk is
/// locked would defeat the point of locking it, by the same rule that keeps
/// its index out of a file. Encrypted disks keep their history in memory while
/// they are unlocked and lose it when they lock.
enum HistoryStore {

    static func directory(for identity: VolumeIdentity) -> URL? {
        guard let base = AppSupport.directory() else { return nil }
        let folder = base
            .appending(path: "History", directoryHint: .isDirectory)
            .appending(path: AppSupport.safeName(for: identity.rawValue), directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func capacityLogFile(for identity: VolumeIdentity) -> URL? {
        directory(for: identity)?.appending(path: "capacity.log")
    }

    static func loadCapacityLog(for identity: VolumeIdentity) -> CapacityLog {
        guard let url = capacityLogFile(for: identity),
              let data = try? Data(contentsOf: url) else { return CapacityLog() }
        return CapacityLog(decoding: data)
    }

    static func save(_ log: CapacityLog, for identity: VolumeIdentity) {
        guard let url = capacityLogFile(for: identity) else { return }
        try? log.encoded().write(to: url, options: .atomic)
    }

    // MARK: - Daily snapshots

    static func daysDirectory(for identity: VolumeIdentity) -> URL? {
        guard let folder = directory(for: identity) else { return nil }
        let days = folder.appending(path: "days", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: days, withIntermediateDirectories: true)
        return days
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    /// One file per local day. A second snapshot on the same day replaces the
    /// first, so "yesterday" means the last look DiskBop had at yesterday.
    static func snapshotFile(_ day: Date, for identity: VolumeIdentity) -> URL? {
        daysDirectory(for: identity)?.appending(path: dayFormatter.string(from: day) + ".hst")
    }

    /// The days on disk, newest first, without reading them.
    static func snapshotDays(for identity: VolumeIdentity) -> [Date] {
        guard let days = daysDirectory(for: identity),
              let names = try? FileManager.default.contentsOfDirectory(atPath: days.path) else {
            return []
        }
        return names
            .filter { $0.hasSuffix(".hst") }
            .compactMap { dayFormatter.date(from: String($0.dropLast(4))) }
            .sorted(by: >)
    }

    static func loadSnapshot(_ day: Date, for identity: VolumeIdentity) -> DirectorySnapshot? {
        guard let url = snapshotFile(day, for: identity),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return DirectorySnapshot(decoding: data)
    }

    /// Applies the retention rules and deletes what they do not keep.
    static func retain(for identity: VolumeIdentity, pins: Set<Date> = []) {
        guard let days = daysDirectory(for: identity) else { return }
        let candidates = snapshotDays(for: identity).map { day in
            let url = days.appending(path: dayFormatter.string(from: day) + ".hst")
            let size = (try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?
                .totalFileAllocatedSize ?? 0
            return SnapshotRetention.Candidate(
                day: day, bytes: Int64(size), isPinned: pins.contains(day)
            )
        }
        let keep = SnapshotRetention.keep(candidates)
        for candidate in candidates where !keep.contains(candidate.day) {
            let url = days.appending(path: dayFormatter.string(from: candidate.day) + ".hst")
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Pins

    /// A day somebody named and asked to keep. "Before the trip", "Before I
    /// deleted the renders" — a comparison point that means something to them
    /// rather than a date.
    struct Pin: Codable, Sendable, Equatable, Identifiable {
        var day: Date
        var name: String

        var id: Date { day }
    }

    /// Ten per disk. A pin is a landmark, and a list of thirty is a timeline
    /// again.
    static let maximumPins = 10

    static func pinsFile(for identity: VolumeIdentity) -> URL? {
        directory(for: identity)?.appending(path: "pins.json")
    }

    static func loadPins(for identity: VolumeIdentity) -> [Pin] {
        guard let url = pinsFile(for: identity), let data = try? Data(contentsOf: url) else {
            return []
        }
        return (try? JSONDecoder().decode([Pin].self, from: data)) ?? []
    }

    @discardableResult
    static func save(_ pins: [Pin], for identity: VolumeIdentity) -> Bool {
        guard let url = pinsFile(for: identity),
              let data = try? JSONEncoder().encode(pins) else { return false }
        do {
            try data.write(to: url, options: .atomic)
            return true
        } catch { return false }
    }

    // MARK: - The change ring

    static func changeLogFile(for identity: VolumeIdentity) -> URL? {
        directory(for: identity)?.appending(path: "changes.log")
    }

    static func loadChangeLog(for identity: VolumeIdentity) -> ChangeLog {
        guard let url = changeLogFile(for: identity),
              let data = try? Data(contentsOf: url) else { return ChangeLog() }
        return ChangeLog(decoding: data)
    }

    /// Puts what a refresh just saw on the end of the file.
    ///
    /// A change log is an append-only thing and was being written out whole
    /// every time a refresh found anything — 25 MB at two hundred thousand
    /// records, every few seconds on a busy disk. Appending costs the size of
    /// what actually happened.
    ///
    /// The whole file is only rewritten when the log lost its head to
    /// retention, which is once a day at most.
    static func append(
        _ changes: [FileChange],
        to log: ChangeLog,
        trimmed: Bool,
        for identity: VolumeIdentity
    ) {
        guard !changes.isEmpty, let url = changeLogFile(for: identity) else { return }
        let path = url.path(percentEncoded: false)
        guard !trimmed, FileManager.default.fileExists(atPath: path) else {
            save(log, for: identity)
            return
        }
        guard let handle = try? FileHandle(forWritingTo: url) else {
            save(log, for: identity)
            return
        }
        defer { try? handle.close() }
        do {
            try handle.seekToEnd()
            try handle.write(contentsOf: ChangeLog.encoded(changes))
        } catch {
            // A file that cannot be appended to is written out again rather
            // than left with half a record on the end of it.
            save(log, for: identity)
        }
    }

    static func save(_ log: ChangeLog, for identity: VolumeIdentity) {
        guard let url = changeLogFile(for: identity) else { return }
        try? log.encoded().write(to: url, options: .atomic)
    }

    /// Removes everything remembered about one disk. Used by *Forget history*
    /// and by *Forget this disk* in the Drawer.
    static func forget(_ identity: VolumeIdentity) {
        guard let folder = directory(for: identity) else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    static func forgetEverything() {
        guard let base = AppSupport.directory() else { return }
        try? FileManager.default.removeItem(at: base.appending(path: "History"))
    }

    /// What the history for one disk takes up, for the Storage settings.
    static func size(of identity: VolumeIdentity) -> Int64 {
        guard let folder = directory(for: identity) else { return 0 }
        return size(ofTreeAt: folder)
    }

    static func size(ofTreeAt url: URL) -> Int64 {
        guard let info = try? url.resourceValues(forKeys: [.isDirectoryKey, .totalFileAllocatedSizeKey])
        else { return 0 }
        if info.isDirectory != true { return Int64(info.totalFileAllocatedSize ?? 0) }
        guard let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]
        ) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            let values = try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey])
            total += Int64(values?.totalFileAllocatedSize ?? 0)
        }
        return total
    }
}

/// Enqueue writes in the order the model accepted them. A forget operation
/// is a barrier. A slow append cannot recreate a file after Forget returns.
enum HistoryWriter {
    private static let writes = DispatchQueue(label: "info.neuroo.DiskBop.history", qos: .utility)

    static func append(
        _ changes: [FileChange],
        to log: ChangeLog,
        trimmed: Bool,
        for identity: VolumeIdentity
    ) {
        writes.async { HistoryStore.append(changes, to: log, trimmed: trimmed, for: identity) }
    }

    static func save(_ log: CapacityLog, for identity: VolumeIdentity) {
        writes.async { HistoryStore.save(log, for: identity) }
    }

    /// Enqueue behind any previous writes. Read a consistent byte snapshot
    /// here but decode its records on the waiting task's executor.
    static func readChanges(for identity: VolumeIdentity) async -> ChangeLog {
        let data: Data? = await withCheckedContinuation { continuation in
            writes.async {
                let bytes = HistoryStore.changeLogFile(for: identity).flatMap { try? Data(contentsOf: $0) }
                continuation.resume(returning: bytes)
            }
        }
        guard !Task.isCancelled, let data else { return ChangeLog() }
        return ChangeLog(decoding: data)
    }

    static func forget(_ identity: VolumeIdentity) {
        writes.sync { HistoryStore.forget(identity) }
    }

    static func forgetEverything() {
        writes.sync { HistoryStore.forgetEverything() }
    }
}
