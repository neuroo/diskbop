//
//  AppModel.swift
//  DiskBop
//

import Foundation
import Observation
import DiskBopCore

/// Everything the window and the menu read.
///
/// Lives on the main actor and holds only values: an `Inventory` is a struct of
/// columns, so handing one to a background scan and getting a new one back
/// never leaves a half-updated index on screen.
@MainActor
@Observable
final class AppModel {

    /// The ways of looking at one disk. Space is first and is where a disk
    /// opens: somebody who opened this app is nearly always answering "what
    /// is taking the room", and the other screens are what they turn to once
    /// they know.
    enum DiskTab: String, Hashable, CaseIterable {
        case space
        case map
        case files
        case changes
        case strata
        case media
        case duplicates
        case tools

        var label: String {
            switch self {
            case .space: "Space"
            case .map: "Map"
            case .files: "Files"
            case .changes: "Changes"
            case .strata: "By year"
            case .media: "Media"
            case .duplicates: "Duplicates"
            case .tools: "AI & coding"
            }
        }
    }

    enum Route: Hashable {
        case disks
        /// Every disk DiskBop has seen that is not connected right now.
        case drawer
        case disk(VolumeIdentity)
    }

    let settings: Settings
    // A sandboxed process's NSHomeDirectory can be the app container.
    // Use this only to recognize paths in a user-authorized inventory.
    var userHome = NSHomeDirectoryForUser(NSUserName()) ?? NSHomeDirectory()
    /// What the background agent says it is doing, and whether it is alive.
    /// See `AppModel+Agent.swift`: while it has a disk, the app does not
    /// watch that disk itself.
    let agent: AgentBridge
    /// The bytes `disks.json` was last written with.
    ///
    /// That file lives in the folder launchd watches, which is how a stopped
    /// agent is told there is new work — so writing it when nothing changed
    /// starts a process for nothing. It was written on every refresh and every
    /// capacity reading, so a disk being written to relaunched the agent every
    /// few seconds, forever. See `saveRecords`.
    @ObservationIgnored var lastWrittenRecords: Data?
    /// What is reading each disk, so unplugging one stops it. See `DiskWork`.
    @ObservationIgnored var diskWork = DiskWork()
    /// Every disk DiskBop knows about.
    ///
    /// Written by discovery, by an opened map, and by the sample data the
    /// screens are rendered from — and by nothing else. It cannot be spelled
    /// `private(set)` any more: discovery lives in its own file, and Swift's
    /// next step up is the whole module.
    var disks: [Disk] = []
    var route: Route = .disks
    var query = FileQuery()
    var results = QueryResults.none
    var isQuerying = false
    var queryIssue: String?
    var queryPage = 0
    @ObservationIgnored var queryTask: Task<Void, Never>?
    @ObservationIgnored var pageCursors: [Int32] = []
    @ObservationIgnored var pageRevision: UInt64?
    @ObservationIgnored var queryDate = Date()
    @ObservationIgnored var pageQuery: FileQuery?
    /// The folders between the scanned root and where we are now, root first.
    /// One entry means we are at the root.
    var trail: [Int32] = [0]
    /// Which of a disk's screens is showing. The browsing location is
    /// shared between them, so opening a folder in Files and switching to
    /// Changes shows that folder's changes.
    var tab: DiskTab = .space
    /// What "now" is being compared with on the Changes screen.
    var comparisonDay: Date?
    /// Sheets that belong to the disk screen rather than to one row.
    var isShowingAllowances = false
    var isShowingYear = false
    var isOpeningList = false
    var isPinning = false
    /// What the Media tab is showing: which lens, which sort, which months.
    var mediaQuery = MediaQuery()
    /// Stacks somebody has opened in the Reel. On the model rather than in the
    /// view so that opening a burst survives changing the lens, and so a
    /// rendered screen can be set up in the state it is meant to show.
    var expandedStacks: Set<Int32> = []
    /// Whether the Reel's Sources table is open. On the model for the same
    /// reason the stacks are: it survives a lens change, and a rendered screen
    /// can be set up in the state it is meant to show.
    var isShowingSources = false
    /// What Sift is showing, and where in it. Empty when Sift is not open.
    var sift = SiftState()
    /// What an offload is doing, and what it did.
    var offloadRun: OffloadRun?
    var offloadOutcome: OffloadOutcome?
    /// What makes the Stop button stop something.
    ///
    /// A token rather than a `Bool`, because the copy runs off the main actor
    /// and this is on it — the flag was only ever read *between* files, so
    /// Stop did nothing at all until the file in progress had finished. On a
    /// forty-gigabyte video over USB that is minutes of a button that looks
    /// broken.
    @ObservationIgnored var offloadToken: ScanToken?
    var isReadingDates = false
    /// The flag the header reader watches, so Stop reaches a task that is off
    /// the main actor.
    var readStop: ScanToken?
    /// The row the keyboard is on. Separate from the review selection: moving
    /// through a list is not choosing anything.
    var focusedNode: Int32?
    /// True once discovery has run at least once, so an empty list before
    /// that is not shown as "no disks".
    var isReady = false

    /// Chosen for review. Node indices are only meaningful together with the
    /// index they came from, so a rescan clears them rather than pointing them
    /// at whatever now has those numbers.
    var review: ReviewSelection = .init()
    var lastOutcome: TrashOutcome?
    @ObservationIgnored var postSpaceNotice: (SpaceNotice) -> Void = Notices.post
    @ObservationIgnored var accessPicker: (URL, String, String) -> URL? = { url, message, prompt in
        FolderAccess.request(startingAt: url, message: message, prompt: prompt)
    }
    @ObservationIgnored var trashDestination: TrashService.Destination = TrashService.trash
    /// Chosen for the Trash and waiting to be confirmed. Empty unless a
    /// confirmation is actually on screen.
    private(set) var pendingTrash: [ReviewSelection.Item] = []
    /// Which disk they were chosen on.
    ///
    /// A confirmation used to outlive the disk it belonged to: ask on one
    /// disk, switch to another, confirm — and the right files move while the
    /// *other* disk's index absorbs the removal and writes the change records.
    private(set) var pendingTrashDisk: VolumeIdentity?
    private var pendingScope: UUID?
    private(set) var isTrashing = false

    /// Captured from a view, because opening a SwiftUI window needs an
    /// action only a view can hand out — and the Dock icon and the menu both
    /// have to be able to bring the window back after it is closed.
    var showWindow: (@MainActor () -> Void)?

    private(set) var capacityTimer: Timer?
    @ObservationIgnored var memoryMonitor: MemoryMonitor?
    var underMemoryPressure = false
    /// Mounting and unmounting both trigger discovery, and a drive being
    /// swapped fires both within a moment. Two interleaved would each rebuild
    /// `disks` from a snapshot the other had already replaced.
    var isDiscovering = false
    @ObservationIgnored var discoveryRequested = false
    @ObservationIgnored var wantsCapacity = false
    /// Not `private`: the watching half of this model lives in
    /// `AppModel+Watching.swift`, and Swift's `private` stops at the file.
    var pendingChanges: [VolumeIdentity: Set<String>] = [:]
    var refreshTasks: [VolumeIdentity: Task<Void, Never>] = [:]

    /// Settings are injected so a test can be given its own, rather than
    /// writing into the preferences of whoever is running the suite. The agent
    /// bridge for the same reason: a test points it at its own folder rather
    /// than at whatever is running on the developer's Mac.
    init(settings: Settings = Settings(), agent: AgentBridge = AgentBridge()) {
        self.settings = settings
        self.agent = agent
    }

    var selectedDisk: Disk? {
        guard case .disk(let identity) = route else { return nil }
        return disks.first { $0.identity == identity }
    }

    var watchedDisks: [Disk] { disks.filter(\.isWatching) }

    /// The drawer: everything DiskBop knows about that is not here.
    var drawerDisks: [Disk] { disks.filter { !$0.volume.isMounted } }

    /// Removes a disk from DiskBop entirely. Nothing on the disk changes.
    func forget(_ disk: Disk) {
        release(disk)
        clearFileData(for: disk)
        clearHistory(on: disk)
        disk.isWatching = false
        disk.bookmark = nil
        disk.toolFolders = [:]
        disk.allowances = [:]
        StoredState.forget(disk.identity)
        disks.removeAll { $0.identity == disk.identity }
        if route == .disk(disk.identity) { select(.drawer) }
        scheduleCapacityChecks()
        saveRecords()
    }

    // MARK: - Lifecycle

    func start() {
        memoryMonitor = MemoryMonitor { [weak self] level in
            self?.memoryPressureChanged(level)
        }
        Task {
            await refreshVolumes(readCapacity: true)
            scheduleCapacityChecks()
            startAgentBridge()
        }
    }

    /// A periodic capacity check, and only while there is something to check.
    ///
    /// Watched internal volumes only: waking a sleeping external disk to
    /// redraw a number nobody is looking at is not a feature. With nothing
    /// watched there is no timer at all, so the app makes no wake-ups of its
    /// own — the generous tolerance lets the system fold the rest in with
    /// whatever else it was already waking for.
    func scheduleCapacityChecks() {
        // Called again whenever the interval changes, so the running timer is
        // replaced rather than left at the old rate.
        capacityTimer?.invalidate()
        capacityTimer = nil
        guard disks.contains(where: {
            $0.isWatching && $0.volume.isMounted && $0.volume.connection == .internalDisk
        }) else {
            return
        }
        let interval = max(60, settings.capacityInterval)
        let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.refreshCapacities(includingExternal: false) }
        }
        // A fifth of the interval, so the system can fold the wake-up in with
        // one it was making anyway.
        timer.tolerance = interval / 5
        capacityTimer = timer
    }

    func stop() {
        memoryMonitor = nil
        cancelFileQuery()
        capacityTimer?.invalidate()
        capacityTimer = nil
        stopAgentBridge()
        for disk in disks {
            disk.recoveryTask?.cancel()
            cancelHistoryWork(on: disk)
            disk.invalidateTools()
            stopFileUpdates(for: disk)
            cancelMedia(for: disk)
            stopFindingDuplicates(on: disk)
            diskWork.stopEverything(on: disk.identity)
            disk.grant?.release()
        }
    }

    /// Replaces the disk list outright. Only discovery and the sample data the
    /// screenshots are rendered from have any business calling this.
    func adopt(_ disks: [Disk]) {
        self.disks = disks
        isReady = true
        runQuery()
    }

    /// Puts a disk made from a file into the list. Maps are not volumes, so
    /// discovery never finds them and must never drop them either.
    func insert(map disk: Disk) {
        disks.removeAll { $0.isMap && $0.volume.name == disk.volume.name }
        disks.append(disk)
    }

    // MARK: - Moving things to the Trash

    /// Direct actions in the map and context menus always preview their
    /// exact target. A directory move includes even filtered or hidden files.
    func requestTrash(_ nodes: [Int32], alwaysConfirm: Bool = false) {
        guard !isTrashing, offloadRun == nil, let disk = selectedDisk, disk.allowsFileChanges,
              let inventory = disk.inventory else { return }
        let items = ReviewSelection.items(for: nodes, in: inventory)
        guard !items.isEmpty else { return }
        lastOutcome = nil
        if settings.confirmsBeforeTrash || alwaysConfirm || items.contains(where: \.isDirectory) {
            pendingScope = disk.scopeID
            pendingTrash = items
            pendingTrashDisk = disk.identity
        } else {
            submitTrash(items, on: disk)
        }
    }

    func confirmPendingTrash() {
        let items = pendingTrash
        let owner = pendingTrashDisk
        let scope = pendingScope
        cancelPendingTrash()
        // The disk moved out from under the question. Nothing happens, which
        // is the only safe answer: the files belong to one disk and the
        // bookkeeping would land on another.
        guard !items.isEmpty, let disk = selectedDisk, owner == disk.identity,
              scope == disk.scopeID else { return }
        submitTrash(items, on: disk)
    }

    private func submitTrash(_ items: [ReviewSelection.Item], on disk: Disk) {
        let scope = disk.scopeID
        Task {
            guard selectedDisk === disk, disk.scopeID == scope else { return }
            await moveToTrash(items)
        }
    }

    func cancelPendingTrash() {
        pendingTrash = []
        pendingTrashDisk = nil
        pendingScope = nil
    }

    /// The one place anything actually moves.
    func moveToTrash(_ items: [ReviewSelection.Item]) async {
        guard offloadRun == nil, let disk = selectedDisk, disk.allowsFileChanges, !isTrashing,
              let inventory = disk.inventory, !items.isEmpty else { return }
        let root = inventory.rootPath
        let prefix = root == "/" ? "/" : root + "/"
        guard items.allSatisfy({ item in
            if item.node == -1 { return review.items[item.path] == item }
            return item.path.hasPrefix(prefix) && item.path != root
                && item.deviceID == inventory.deviceID
        }) else { return }
        let scope = disk.scopeID
        let token = diskWork.begin(ScanToken(), on: disk.identity)
        isTrashing = true
        defer {
            diskWork.end(token, on: disk.identity)
            isTrashing = false
        }

        let outcome = await TrashService.move(items, using: trashDestination, token: token)
        guard disk.scopeID == scope, !token.isCancelled else { return }
        if selectedDisk === disk { lastOutcome = outcome }
        await reflectMoves(outcome, items: items, on: disk)
    }

    // MARK: - Browsing and searching

    /// Normally prebuilt when the index changes. Building it here is the
    /// fallback for the first browse after a snapshot is loaded.
    /// The map a screen needs to walk down this disk, built once and kept.
    func childIndex(for disk: Disk) -> ChildIndex {
        guard let inventory = disk.inventory else {
            return ChildIndex(Inventory.empty(root: disk.volume.url ?? URL(filePath: "/")))
        }
        return childIndex(for: disk, inventory: inventory)
    }

    /// The map for *this* inventory, never merely the one the disk is holding.
    ///
    /// A `ChildIndex` is a bag of node numbers, and node numbers belong to one
    /// state of one index. A scan assigns the new inventory and then awaits its
    /// new map, so for the length of that await the disk holds an inventory
    /// and a map that do not go together — and a map built from a larger index
    /// hands out node numbers past the end of a smaller one's columns. That is
    /// not a wrong answer, it is a read off the end of a 32 MB array, and it
    /// segfaulted the app while a scan was running.
    ///
    /// `accounts(for:)` is the same check `InventoryRefresh` has always made
    /// before reading a carried map. It was `internal`, so the app could not
    /// make it.
    private func childIndex(for disk: Disk, inventory: Inventory) -> ChildIndex {
        if let existing = disk.childIndex, existing.accounts(for: inventory) { return existing }
        let built = ChildIndex(inventory)
        disk.childIndex = built
        return built
    }

    /// Goes into a folder. Files and packages are not folders to go into.
    func open(folder node: Int32) {
        guard let disk = selectedDisk, let inventory = disk.inventory else { return }
        if node > 0, Int(node) < inventory.count, inventory.flags(of: Int(node)).contains(.unreadable) {
            chooseSkippedFolder(node, on: disk, in: inventory)
            return
        }
        guard InventoryQuery.isNavigable(node, in: inventory) else { return }
        query.scope = node
        focusedNode = nil
        runQuery()
    }

    func resetDiskSelection() {
        cancelPendingTrash()
        review.clear()
        focusedNode = nil
        lastOutcome = nil
        offloadOutcome = nil
        sift = SiftState()
        expandedStacks.removeAll()
        mediaQuery = MediaQuery()
        isShowingAllowances = false
        isOpeningList = false
        isShowingYear = false
    }

    func select(_ route: Route) {
        guard route != self.route else { return }
        // A question about one disk's files has no meaning on another's.
        resetDiskSelection()
        self.route = route
        query = FileQuery()
        query.sort = settings.defaultSort
        tab = .space
        comparisonDay = nil
        runQuery()
    }
}
