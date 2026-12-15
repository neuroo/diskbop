//
//  WatchedDisk.swift
//  DiskBopAgentCore
//

import DiskBopCore
import Foundation

/// One disk the agent is keeping current, and everything it holds while it
/// does.
///
/// There is no `Disk` here and there deliberately is not one: that class is
/// the window's model, full of things a headless process has no business
/// having — a review selection, a browsing location, thumbnails. This is the
/// index, the folder it came from, and the watcher on it.
@MainActor
final class WatchedDisk {

    let identity: VolumeIdentity
    let name: String
    let mediaKind: MediaKind
    var maximumEntries: Int
    /// The authorised folder, and the security scope that keeps it readable.
    /// Released when the disk is let go of: leaving scopes open indefinitely
    /// leaks kernel resources.
    let root: URL
    let bookmark: Data
    let watchID = UUID()
    private var isScopeOpen: Bool

    let indexFile: URL
    var inventory: Inventory
    /// Parent-to-children for `inventory`, kept between refreshes because a
    /// refresh needs one and patching it costs what changed rather than what
    /// the disk holds. Eight megabytes a million entries, against an index
    /// that already costs fifty-six and a half.
    var childIndex: ChildIndex?
    var watcher: FileWatcher?
    var token: ScanToken?

    /// Changed directories waiting for the debounce to run out.
    var pending: Set<String> = []
    var wantsReconciliation = false
    var refreshPacing = IndexUpkeep.Pacing()

    func enqueue(_ paths: some Sequence<String>) {
        guard !wantsReconciliation else { return }
        if !IndexUpkeep.enqueue(paths, into: &pending) { wantsReconciliation = true }
    }

    var replay: Task<Void, Never>?
    var saveTask: Task<Void, Never>?
    var saveDeferred = false
    var refreshTask: Task<Void, Never>?

    /// When the index file on disk was last written, by anybody. What tells
    /// a write of the app's apart from one of ours.
    var indexWrittenAt: Date?
    /// When *this process* last wrote it, which is what the once-a-minute
    /// throttle is about. Nil until it has.
    var indexSavedAt: Date?
    var lastCheckedAt: Date?
    var capacity: CapacityReading?

    init?(record: DiskRecord, indexFile: URL, inventory: Inventory) {
        guard record.isKeptCurrentInBackground, let bookmark = record.bookmark,
              let root = Self.resolve(bookmark),
              root.standardizedFileURL.path == inventory.root.standardizedFileURL.path else { return nil }
        self.bookmark = bookmark
        self.identity = record.identity
        self.name = record.name
        self.mediaKind = record.mediaKind
        self.maximumEntries = record.maximumEntries ?? ScanOptions().maximumEntries
        self.root = root
        self.isScopeOpen = root.startAccessingSecurityScopedResource()
        self.indexFile = indexFile
        self.inventory = inventory
        self.capacity = record.capacity
    }

    /// Whether the folder this disk was authorised through is actually here.
    /// A disk that was unplugged resolves to a path that is no longer a
    /// directory, and reading it would be reading nothing.
    var isMounted: Bool {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(
            atPath: root.path(percentEncoded: false), isDirectory: &isDirectory
        )
        return exists && isDirectory.boolValue
    }

    func release() {
        replay?.cancel()
        replay = nil
        saveTask?.cancel()
        saveTask = nil
        saveDeferred = false
        token?.cancel()
        token = nil
        refreshTask?.cancel()
        refreshTask = nil
        watcher?.stop()
        watcher = nil
        pending.removeAll()
        guard isScopeOpen else { return }
        root.stopAccessingSecurityScopedResource()
        isScopeOpen = false
    }

    deinit {
        // `release()` is main-actor work; the scope is not, and it is the one
        // thing that has to be handed back however this object goes away.
        if isScopeOpen { root.stopAccessingSecurityScopedResource() }
    }

    /// The status file's account of this disk.
    var entry: AgentStatus.DiskEntry {
        AgentStatus.DiskEntry(
            identity: identity,
            indexWrittenAt: indexWrittenAt,
            entryCount: inventory.count,
            capacity: capacity
        )
    }

    /// How hard to work this disk, from the media it is on. Always passive:
    /// nobody asked for any of this, so it runs at background priority and
    /// yields to whatever the person at the Mac is doing.
    var scanOptions: ScanOptions {
        var options = ScanOptions.recommended(for: mediaKind)
        options.maximumEntries = maximumEntries
        options.isPassive = true
        options.isBackgroundAgent = true
        options.recordsChanges = false
        options.workerCount = min(2, options.workerCount)
        return options
    }

    /// Free space, read when there is already a reason to have gone to this
    /// disk. Never on a timer: waking a sleeping drive to refresh a number
    /// nobody is looking at is the behaviour DiskBop exists not to have.
    func readCapacity() {
        var url = root
        url.removeAllCachedResourceValues()
        guard let values = try? url.resourceValues(forKeys: [
            .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
        ]), let total = values.volumeTotalCapacity, total > 0 else { return }
        capacity = CapacityReading(
            total: Int64(total),
            available: Int64(values.volumeAvailableCapacity ?? 0),
            purgeable: nil,
            metric: .available,
            readAt: Date()
        )
    }

    /// The folder back from the bookmark the app was granted. There is no
    /// other way in: the open panel is the grant, and this process has no
    /// window to show one in.
    ///
    /// The plain resolve is the fallback, not an afterthought. A security
    /// scope belongs to a code signature, and it is only inside the signed
    /// bundle that this process and the app share one — a build run straight
    /// from SwiftPM has no sandbox and its bookmarks resolve without a scope.
    private static func resolve(_ data: Data) -> URL? {
        var isStale = false
        if let url = try? URL(
            resolvingBookmarkData: data,
            options: [.withSecurityScope, .withoutUI, .withoutMounting],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) { return url }
        return try? URL(
            resolvingBookmarkData: data,
            options: [.withoutUI, .withoutMounting],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
    }
}
