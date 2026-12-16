//
//  AgentBridge.swift
//  DiskBop
//

import Foundation
import Observation
import DiskBopCore

/// The agent writes status only when something changes. A quiet disk and a
/// crashed agent can leave the same status file, so always check the live lock.
@MainActor
@Observable
final class AgentBridge {
    private(set) var status: AgentStatus?

    @ObservationIgnored private let statusFile: URL?
    @ObservationIgnored private let lockFile: URL?
    @ObservationIgnored private let indexes: URL?
    @ObservationIgnored private let readIndex: @MainActor (URL) async -> Inventory?
    @ObservationIgnored private var watcher: FileWatcher?

    init(
        statusFile: URL? = AppSupport.agentStatusFile(),
        lockFile: URL? = AppSupport.agentLockFile(),
        indexes: URL? = AppSupport.indexesFolder(),
        readIndex: @escaping @MainActor (URL) async -> Inventory? = ScanService.loadIndex(from:)
    ) {
        self.statusFile = statusFile
        self.lockFile = lockFile
        self.indexes = indexes
        self.readIndex = readIndex
    }

    var isAlive: Bool {
        guard let lockFile else { return false }
        return AgentLock.isHeld(at: lockFile)
    }

    func isKeeping(_ identity: VolumeIdentity) -> Bool {
        entry(for: identity) != nil
    }

    func entry(for identity: VolumeIdentity) -> AgentStatus.DiskEntry? {
        guard let entry = status?.entry(for: identity), isAlive else { return nil }
        return entry
    }

    func loadIndex(for identity: VolumeIdentity) async -> Inventory? {
        guard let indexes else { return nil }
        return await readIndex(indexes.appending(path: AppSupport.indexFileName(for: identity.rawValue)))
    }

    func start(onChange: @escaping @MainActor () -> Void) {
        guard watcher == nil, let indexes else { return }
        watcher = FileWatcher(paths: [indexes.path(percentEncoded: false)]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard self?.watcher != nil else { return }
                onChange()
            }
        }
    }

    func stop() {
        watcher?.stop()
        watcher = nil
        status = nil
    }

    func reload() {
        status = statusFile.flatMap(AgentStatus.read(from:))
    }
}
