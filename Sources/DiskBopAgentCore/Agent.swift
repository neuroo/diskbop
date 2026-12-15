//
//  Agent.swift
//  DiskBopAgentCore
//

import DiskBopCore
import Foundation

/// Keeps watched disks' indexes current while DiskBop is closed.
///
/// The app is the only thing that decides what is watched; this reads that
/// decision out of `disks.json` and does the upkeep. It has no window, no
/// notifications and no opinions: it reads names, sizes and dates, writes the
/// indexes the app will open next time, and says what it has in `status.json`
/// so the app knows not to do the same work twice.
///
/// There is no timer here. Everything it does begins with an FSEvents
/// notification — a watched disk changed, or the app rewrote `disks.json`.
/// Whether it is running is answered by an exclusive `flock` it holds for its
/// lifetime, which the kernel drops however the process ends, so nothing has
/// to be written on a clock to keep saying so.
///
/// It lives in a library rather than in the executable so it can be driven
/// from a test: this is the part of DiskBop that runs for hours with nobody
/// looking at it, which makes it the part least able to afford being the part
/// nobody checks. Deciding to end the process is deliberately not its job —
/// `onFinished` is, and `main.swift` is what turns that into `exit`.
///
/// It opens no file's contents, moves nothing, deletes nothing, and writes
/// nowhere but the folder it was handed.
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
    private var adoptions = 0

    /// Called when there is nothing left to keep current. `main.swift` makes
    /// this `exit`; a test makes it a flag it can look at.
    public var onFinished: (@MainActor () -> Void)?

    /// How much work has actually been done.
    ///
    /// Not diagnostics: these are what the test asserts *stop moving*. The
    /// failure this process has to rule out is a refresh it causes itself,
    /// which shows up as a number that keeps climbing while nothing is
    /// happening — and waiting to see whether it climbs is not a test.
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
        // Another agent is already doing this. Two of them would walk the same
        // trees and write over each other's indexes.
        guard let claim = AgentLock.Claim(at: paths.lockFile) else { return .alreadyRunning }
        self.claim = claim
        memoryMonitor = MemoryMonitor { [weak self] level in
            self?.memoryPressureChanged(level)
        }

        await adopt()
        guard !disks.isEmpty else {
            stop()
            return .nothingToDo
        }
        watchOwnFolder()
        writeStatus()
        return .running
    }

    /// Lets go of everything: the disks, the watchers, the status file and the
    /// lock. After this the app is free to take the work back, which is
    /// exactly what it should do.
    ///
    /// The status file goes because one that outlives its agent would tell the
    /// app about indexes nobody is keeping current. The lock file stays: it is
    /// unlocked the moment the claim goes, which already reads as "no agent",
    /// and removing it would race whoever is opening it.
    public func stop() {
        memoryMonitor = nil
        underMemoryPressure = false
        for disk in disks.values { disk.release() }
        disks.removeAll()
        ownWatcher?.stop()
        ownWatcher = nil
        try? FileManager.default.removeItem(at: paths.statusFile)
        claim = nil
    }

    /// Nothing left to keep current.
    ///
    /// launchd brings the process back when the app changes what it watches —
    /// that is what `WatchPaths` on the folder above is for — so stopping is
    /// how an agent with no work costs nothing, rather than sitting in memory
    /// waiting for a disk that may never arrive.
    private func finish() {
        stop()
        onFinished?()
    }

    /// Reads what the app watches and brings this process into line with it:
    /// disks it has not got are taken up, disks the app no longer watches are
    /// let go.
    func adopt() async {
        adoptions += 1
        defer { adoptions -= 1 }
        recordsReadAt = modificationDate(of: paths.disksFile)
        let stamp = recordsReadAt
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
        for record in records where disks[record.identity] == nil {
            guard let disk = await take(up: record) else { continue }
            guard disks[record.identity] == nil, claim != nil, recordsReadAt == stamp else {
                disk.release()
                continue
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
    }

    /// Takes up one disk, or does not.
    ///
    /// No index means there is nothing to keep current. The first walk of a
    /// disk is a real piece of work that somebody asked for and can watch
    /// happen, so it belongs to the app; this process picks up where that left
    /// off and never starts one of its own behind somebody's back.
    private func take(up record: DiskRecord) async -> WatchedDisk? {
        let file = paths.indexFile(for: record.identity)
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)),
              let inventory = await AgentWork.loadIndex(from: file) else { return nil }
        guard let disk = WatchedDisk(record: record, indexFile: file, inventory: inventory) else {
            return nil
        }
        guard disk.isMounted else {
            disk.release()
            return nil
        }
        disk.indexWrittenAt = modificationDate(of: file)
        disk.readCapacity()
        return disk
    }

    // MARK: - Our own folder

    /// The app rewrites `disks.json` whenever somebody starts or stops
    /// watching a disk, and it rewrites an index whenever a scan it was asked
    /// for finishes. Both land in this folder, and both are things this
    /// process has to notice.
    ///
    /// It cannot rely on the disk watchers for this: the folder is only inside
    /// a watched scope when somebody happened to authorise their home folder.
    private func watchOwnFolder() {
        guard ownWatcher == nil else { return }
        ownWatcher = FileWatcher(
            paths: [paths.ownPath]
        ) { [weak self] changes in
            Task { @MainActor [weak self] in await self?.ownFolderChanged(changes) }
        }
    }

    /// Recursive, so this hears about its own index writes as well. That is
    /// not a loop: the comparisons below find nothing newer than what this
    /// process just wrote, and it goes back to sleep.
    func ownFolderChanged(_ changes: FileChanges) async {
        // `disks.json` sits directly in the folder, so an event naming the
        // folder itself is the only one that can be about it.
        if changes.needsFullReconciliation || changes.directories.contains(paths.ownPath) {
            await adoptIfRecordsChanged()
            if disks.isEmpty, adoptions == 0 {
                finish()
                return
            }
        }
        await adoptForeignIndexes()
    }

    private func adoptIfRecordsChanged() async {
        guard modificationDate(of: paths.disksFile) != recordsReadAt else { return }
        let before = Set(disks.keys)
        await adopt()
        guard Set(disks.keys) != before else { return }
        writeStatus()
    }

    /// Somebody else wrote one of these indexes — the app, after a scan its
    /// owner asked for and watched happen.
    ///
    /// Theirs is the newer answer and this process has to take it. Carrying on
    /// from the index in memory would overwrite their scan the next time
    /// anything changed, with a view of the disk from before it, and nothing
    /// would say so.
    func adoptForeignIndexes() async {
        for disk in disks.values {
            guard let written = modificationDate(of: disk.indexFile),
                  let ours = disk.indexWrittenAt, written > ours,
                  let inventory = await AgentWork.loadIndex(from: disk.indexFile),
                  disks[disk.identity] === disk, written == modificationDate(of: disk.indexFile),
                  inventory.root.standardizedFileURL.path == disk.root.standardizedFileURL.path,
                  disk.indexWrittenAt == ours else { continue }
            disk.token?.cancel()
            disk.token = nil
            disk.saveTask?.cancel()
            disk.saveTask = nil
            disk.saveDeferred = false
            disk.inventory = inventory
            // Their numbering, not ours. `accounts(for:)` refuses a map from
            // another index now, but the map is worthless either way and
            // keeping it only invites the next person to trust it.
            disk.childIndex = nil
            disk.indexWrittenAt = written
            catchUpWhileAway(disk)
            writeStatus()
        }
    }

    // MARK: - Saying so

    /// Written when something has actually changed, and at no other time.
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
