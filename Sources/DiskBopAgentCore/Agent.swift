//
//  Agent.swift
//  DiskBopAgentCore
//

import DiskBopCore
import Foundation

/// Watches the disks authorized in disks.json. The app reads status.json
/// after checking the agent's lock. Neither side needs a heartbeat.
@MainActor
public final class Agent {

    /// What happened when the agent tried to start.
    public enum Outcome: Sendable, Equatable {
        /// Watching, and it will keep going until something stops it.
        case running
        /// No watched disk has an index to keep current. Nothing to do, so
        /// the process should stop; launchd brings it back when the app
        /// changes what it watches.
        case nothingToDo
        /// Another agent holds the lock and is already doing this.
        case alreadyRunning
    }

    let paths: AgentPaths
    var disks: [VolumeIdentity: WatchedDisk] = [:]
    /// Held for the lifetime of the process. This is what the app asks.
    private var claim: AgentLock.Claim?
    /// Watches the app's own folder, for `disks.json` being rewritten and for
    /// an index somebody else replaced.
    private var ownWatcher: FileWatcher?
    private var memoryMonitor: MemoryMonitor?
    var underMemoryPressure = false
    /// When `disks.json` was last read, so an event about some other file in
    /// that folder costs one comparison rather than a decode.
    private var recordsReadAt: Date?
    private var pendingRecords: [DiskRecord] = []
    lazy var indexReload = IndexReload { [weak self] in
        await self?.reloadFromApp()
    }

    /// Called when there is nothing left to keep current. `main.swift` makes
    /// this `exit`; a test makes it a flag it can look at.
    public var onFinished: (@MainActor () -> Void)?

    private(set) var refreshCount = 0
    private(set) var indexWriteCount = 0

    public init(paths: AgentPaths) {
        self.paths = paths
    }

    /// The real one, against whatever `AppSupport` resolves.
    public static func standard() -> Agent? {
        AgentPaths.standard().map(Self.init(paths:))
    }

    // MARK: - Lifecycle

    @discardableResult
    public func start() async -> Outcome {
        paths.create()
        guard let claim = AgentLock.Claim(at: paths.lockFile) else { return .alreadyRunning }
        self.claim = claim
        memoryMonitor = MemoryMonitor { [weak self] level in
            self?.memoryPressureChanged(level)
        }

        readRecords()
        await adoptPendingDisks()
        guard !disks.isEmpty else {
            stop()
            return .nothingToDo
        }
        watchOwnFolder()
        writeStatus()
        return .running
    }

    /// Keep the lock file in place. Removing it could race the next agent opening it.
    public func stop() {
        memoryMonitor = nil
        indexReload.stop()
        indexReload.setPaused(false)
        pendingRecords.removeAll()
        recordsReadAt = nil
        underMemoryPressure = false
        for disk in disks.values { disk.release() }
        disks.removeAll()
        ownWatcher?.stop()
        ownWatcher = nil
        try? FileManager.default.removeItem(at: paths.statusFile)
        claim = nil
    }

    /// launchd starts the helper again when the app changes its watched disks.
    private func finish() {
        stop()
        onFinished?()
    }

    /// Release revoked bookmarks immediately, even while large reads are paused.
    private func readRecords() {
        recordsReadAt = modificationDate(of: paths.disksFile)
        let records = DiskRecord.read(from: paths.disksFile)
            .filter(\.isKeptCurrentInBackground)
        let wanted = Dictionary(records.map { ($0.identity, $0) }, uniquingKeysWith: { first, _ in first })
        for (identity, disk) in disks {
            let record = wanted[identity]
            let limit = record?.maximumEntries ?? ScanOptions().maximumEntries
            if record?.bookmark == disk.bookmark, disk.isMounted {
                disk.maximumEntries = limit
                continue
            }
            disk.release()
            disks[identity] = nil
        }
        pendingRecords = records.filter { disks[$0.identity] == nil }
    }

    private func adoptPendingDisks() async {
        let stamp = recordsReadAt
        for record in pendingRecords where disks[record.identity] == nil {
            guard !Task.isCancelled, recordsReadAt == stamp else { return }
            guard let disk = await take(up: record) else { continue }
            guard !Task.isCancelled, claim != nil, recordsReadAt == stamp else {
                disk.release()
                return
            }
            disks[record.identity] = disk
            watch(disk)
            if disk.watcher == nil {
                disk.release()
                disks[record.identity] = nil
            } else {
                catchUpWhileAway(disk)
            }
        }
        if !Task.isCancelled, recordsReadAt == stamp { pendingRecords.removeAll() }
    }

    /// The app performs a disk's first scan. The helper needs an existing index.
    private func take(up record: DiskRecord) async -> WatchedDisk? {
        let file = paths.indexFile(for: record.identity)
        guard let written = modificationDate(of: file),
              let inventory = await AgentWork.loadIndex(from: file),
              !Task.isCancelled, written == modificationDate(of: file) else { return nil }
        guard let disk = WatchedDisk(record: record, indexFile: file, inventory: inventory) else {
            return nil
        }
        guard disk.isMounted else {
            disk.release()
            return nil
        }
        disk.indexWrittenAt = written
        disk.readCapacity()
        return disk
    }

    // MARK: - Our own folder

    /// The app's container may be outside all watched disks.
    private func watchOwnFolder() {
        guard ownWatcher == nil else { return }
        ownWatcher = FileWatcher(
            paths: [paths.ownPath]
        ) { [weak self] changes in
            Task { @MainActor [weak self] in
                guard let self, self.ownWatcher != nil else { return }
                self.ownFolderChanged(changes)
            }
        }
    }

    func ownFolderChanged(_ changes: FileChanges) {
        if changes.needsFullReconciliation || changes.directories.contains(paths.ownPath),
           modificationDate(of: paths.disksFile) != recordsReadAt {
            let previous = disks.count
            readRecords()
            if disks.isEmpty, pendingRecords.isEmpty {
                finish()
                return
            }
            if disks.count != previous { writeStatus() }
        }
        indexReload.request()
    }

    private func reloadFromApp() async {
        if !pendingRecords.isEmpty {
            let previous = disks.count
            await adoptPendingDisks()
            guard !Task.isCancelled else { return }
            if disks.isEmpty, pendingRecords.isEmpty {
                finish()
                return
            }
            if disks.count != previous { writeStatus() }
        }
        await adoptForeignIndexes()
    }

    /// The app can replace a watched index with the result of a manual scan.
    private func adoptForeignIndexes() async {
        for disk in disks.values {
            guard !Task.isCancelled else { return }
            guard let written = modificationDate(of: disk.indexFile),
                  let ours = disk.indexWrittenAt, written > ours,
                  let inventory = await AgentWork.loadIndex(from: disk.indexFile),
                  !Task.isCancelled, disks[disk.identity] === disk,
                  written == modificationDate(of: disk.indexFile),
                  inventory.root.standardizedFileURL.path == disk.root.standardizedFileURL.path,
                  disk.indexWrittenAt == ours else { continue }
            disk.token?.cancel()
            disk.token = nil
            disk.saveTask?.cancel()
            disk.saveTask = nil
            disk.saveDeferred = false
            disk.inventory = inventory
            disk.childIndex = nil
            disk.indexWrittenAt = written
            catchUpWhileAway(disk)
            writeStatus()
        }
    }

    func writeStatus() {
        let status = AgentStatus(
            pid: ProcessInfo.processInfo.processIdentifier,
            writtenAt: Date(),
            disks: disks.values.map(\.entry).sorted { $0.identity.rawValue < $1.identity.rawValue }
        )
        try? status.write(to: paths.statusFile)
    }

    func noteRefresh() { refreshCount += 1 }
    func noteIndexWrite() { indexWriteCount += 1 }

    /// A disk that can no longer be read is not this process's problem to
    /// solve: there is no panel to offer and nobody here to show it to.
    func letGo(_ identity: VolumeIdentity) {
        disks[identity]?.release()
        disks[identity] = nil
        guard disks.isEmpty else {
            writeStatus()
            return
        }
        finish()
    }

    func modificationDate(of url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }
}
