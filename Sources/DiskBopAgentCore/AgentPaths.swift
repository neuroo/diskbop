//
//  AgentPaths.swift
//  DiskBopAgentCore
//

import DiskBopCore
import Foundation

/// Where the agent reads and writes, as one value it is handed rather than a
/// set of globals it looks up.
///
/// Injected for the same reason `Settings` is injected into `AppModel`: a test
/// gets its own folder instead of the one belonging to whoever is running the
/// suite. That matters more here than it does for settings — the thing most
/// worth testing about this process is that its own writes do not become work,
/// and a test of that has to know exactly which folder "its own" means.
public struct AgentPaths: Sendable {

    /// `…/Application Support/DiskBop`, with no trailing slash. Comparisons
    /// against FSEvents paths are made against this, and an event never
    /// carries one — see `AppSupport.ownPath`.
    public let ownPath: String
    public let folder: URL
    public let indexes: URL
    public let disksFile: URL
    public let statusFile: URL
    public let lockFile: URL

    public init(folder: URL) {
        self.folder = folder
        var own = folder.path(percentEncoded: false)
        while own.count > 1, own.hasSuffix("/") { own.removeLast() }
        self.ownPath = own
        self.indexes = folder.appending(path: "Indexes", directoryHint: .isDirectory)
        self.disksFile = folder.appending(path: "disks.json", directoryHint: .notDirectory)
        self.statusFile = indexes.appending(path: "status.json", directoryHint: .notDirectory)
        self.lockFile = indexes.appending(path: "agent.lock", directoryHint: .notDirectory)
    }

    /// The real one: whatever `AppSupport` resolves, which is the container
    /// under the sandbox and `~/Library/Application Support/DiskBop` outside
    /// it. `nil` when the folder cannot be made, which leaves the agent with
    /// nowhere to read what it is meant to watch.
    public static func standard() -> Self? {
        AppSupport.directory().map(Self.init(folder:))
    }

    /// One disk's index, named the way the app names it. Through
    /// `AppSupport` rather than beside it, so there is still exactly one
    /// derivation of that filename.
    public func indexFile(for identity: VolumeIdentity) -> URL {
        indexes.appending(
            path: AppSupport.indexFileName(for: identity.rawValue), directoryHint: .notDirectory
        )
    }

    /// Makes the folders. Called once at startup; the app normally has them
    /// already, and an agent that runs first should not fall over because it
    /// does not.
    public func create() {
        try? FileManager.default.createDirectory(at: indexes, withIntermediateDirectories: true)
    }
}
