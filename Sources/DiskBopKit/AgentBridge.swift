//
//  AgentBridge.swift
//  DiskBop
//

import Foundation
import Observation
import DiskBopCore

/// The app's view of the background agent.
///
/// Two processes that both watch the same tree do the work twice and write
/// over each other's answers, so exactly one of them keeps a disk current at a
/// time. This is how the app finds out which.
///
/// Liveness comes from the kernel, not from the agent's own account of itself:
/// the agent holds an exclusive `flock` for its lifetime and this tries to
/// take it. The answer is exact — there is no window in which a process that
/// died a moment ago still looks alive — and it costs nothing, because nothing
/// has to be written on a clock to keep it true. The status file beside it
/// carries what each index knows, and is read only once the lock has said
/// there is somebody there.
///
/// Nothing here is a channel. The agent is not sent instructions and cannot
/// send any: it says what it has, and both sides decide for themselves.
@MainActor
@Observable
final class AgentBridge {

    private(set) var status: AgentStatus?

    @ObservationIgnored private let statusFile: URL?
    @ObservationIgnored private let lockFile: URL?
    @ObservationIgnored private let indexes: URL?
    @ObservationIgnored private var watcher: FileWatcher?
    /// Which version of each index the app has already taken from the agent.
    @ObservationIgnored private var loaded: [VolumeIdentity: Date] = [:]

    init(
        statusFile: URL? = AppSupport.agentStatusFile(),
        lockFile: URL? = AppSupport.agentLockFile(),
        indexes: URL? = AppSupport.indexesFolder()
    ) {
        self.statusFile = statusFile
        self.lockFile = lockFile
        self.indexes = indexes
    }

    /// Whether an agent is running right now.
    ///
    /// Asked of the lock every time rather than cached: it is one `open` and
    /// one `flock`, and a stale answer here means either two processes walking
    /// the same tree or nobody walking it.
    var isAlive: Bool {
        guard let lockFile else { return false }
        return AgentLock.isHeld(at: lockFile)
    }

    /// Whether the agent is the one keeping this particular disk current.
    ///
    /// Per disk, not per process: an agent that is alive but has never heard
    /// of this disk — no index yet, or the app started watching it a moment
    /// ago — must not stop the app from watching it, or nobody would.
    func isKeeping(_ identity: VolumeIdentity) -> Bool {
        isAlive && status?.entry(for: identity) != nil
    }

    func entry(for identity: VolumeIdentity) -> AgentStatus.DiskEntry? {
        guard isAlive else { return nil }
        return status?.entry(for: identity)
    }

    /// Whether the agent has written an index the app has not taken yet.
    ///
    /// Compared against what was last read rather than against the app's own
    /// save stamp: the two processes write the same file, and "newer than the
    /// last time I wrote it" would reload an index the app had just written
    /// itself.
    func hasNewerIndex(for identity: VolumeIdentity) -> Bool {
        guard let written = entry(for: identity)?.indexWrittenAt else { return false }
        guard let taken = loaded[identity] else { return true }
        return written > taken
    }

    func noteIndexLoaded(_ identity: VolumeIdentity) {
        loaded[identity] = entry(for: identity)?.indexWrittenAt ?? Date()
    }

    // MARK: - Watching for it

    /// Starts watching the index folder, and reads what is there now.
    ///
    /// The folder rather than the status file, because the same notification
    /// covers everything the app needs to know: that an agent has come or gone
    /// — both of which move the status file — and that an index it is holding
    /// in memory has been rewritten underneath it.
    func start(onChange: @escaping @MainActor () -> Void) {
        reload()
        guard watcher == nil, let indexes else { return }
        watcher = FileWatcher(paths: [indexes.path(percentEncoded: false)]) { _ in
            Task { @MainActor in onChange() }
        }
    }

    func stop() {
        watcher?.stop()
        watcher = nil
    }

    /// A missing, unreadable or outdated status file is nothing to read, not
    /// an error: it means the app is on its own, which is what it was before
    /// there was an agent at all.
    func reload() {
        status = statusFile.flatMap(AgentStatus.read(from:))
    }
}
