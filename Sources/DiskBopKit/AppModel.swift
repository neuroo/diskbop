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

    /// The five ways of looking at one disk.
    enum DiskTab: String, Hashable, CaseIterable {
        case files
        case changes
        case strata
        case media
        case duplicates

        var label: String {
            switch self {
            case .files: "Files"
            case .changes: "Changes"
            case .strata: "Strata"
            case .media: "Media"
            case .duplicates: "Duplicates"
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
    /// Every disk DiskBop knows about.
    ///
    /// Written by discovery, by an opened map, and by the sample data the
    /// screens are rendered from — and by nothing else. It cannot be spelled
    /// `private(set)` any more: discovery lives in its own file, and Swift's
    /// next step up is the whole module.
    var disks: [Disk] = []
    var route: Route = .disks
    var query = FileQuery()
    private(set) var results = QueryResults.none
    /// The folders between the scanned root and where we are now, root first.
    /// One entry means we are at the root.
    private(set) var trail: [Int32] = [0]
    /// Which of a disk's screens is showing. The browsing location is
    /// shared between them, so opening a folder in Files and switching to
    /// Changes shows that folder's changes.
    var tab: DiskTab = .files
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
    /// The flag the duplicate scan watches, so Stop reaches a task that is off
    /// the main actor.
    var duplicateStop: ScanToken?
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
    /// Chosen for the Trash and waiting to be confirmed. Empty unless a
    /// confirmation is actually on screen.
    private(set) var pendingTrash: [ReviewSelection.Item] = []
    /// Which disk they were chosen on.
    ///
    /// A confirmation used to outlive the disk it belonged to: ask on one
    /// disk, switch to another, confirm — and the right files moved while the
    /// *other* disk's index absorbed the removal and wrote the change records.
    /// Two indexes wrong from one click.
    private(set) var pendingTrashDisk: VolumeIdentity?
    private(set) var isTrashing = false

    /// Captured from a view, because opening a SwiftUI window needs an
    /// action only a view can hand out — and the Dock icon and the menu both
    /// have to be able to bring the window back after it is closed.
    var showWindow: (@MainActor () -> Void)?

    private var capacityTimer: Timer?
    /// Mounting and unmounting both trigger discovery, and a drive being
    /// swapped fires both within a moment. Two of these interleaved would each
    /// rebuild `disks` from a snapshot the other had already replaced.
    /// One discovery at a time. Two overlapping ones would each rebuild the
    /// list from their own snapshot, and the later answer would not always
    /// win.
    var isDiscovering = false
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
        StoredState.forget(disk.identity)
        disks.removeAll { $0.identity == disk.identity }
        if route == .disk(disk.identity) { route = .drawer }
        saveRecords()
    }

    // MARK: - Lifecycle

    func start() {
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
        guard disks.contains(where: { $0.isWatching && $0.volume.connection == .internalDisk }) else {
            return
        }
        let interval = settings.capacityInterval
        let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in
            Task { @MainActor [weak self] in await self?.refreshCapacities(includingExternal: false) }
        }
        // A fifth of the interval, so the system can fold the wake-up in with
        // one it was making anyway.
        timer.tolerance = interval / 5
        capacityTimer = timer
    }

    func stop() {
        capacityTimer?.invalidate()
        capacityTimer = nil
        stopAgentBridge()
        for disk in disks {
            disk.scanToken?.cancel()
            disk.watcher?.stop()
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

    // MARK: - Access

    /// Gets a disk's folder back from the bookmark it was granted with.
    func restoreAccess(for disk: Disk) {
        guard disk.accessURL == nil, disk.volume.isMounted, let bookmark = disk.bookmark else { return }
        guard let resolved = FolderAccess.resolve(bookmark) else {
            disk.bookmark = nil
            return
        }
        if let refreshed = resolved.refreshed { disk.bookmark = refreshed }
        disk.grant = FolderAccess.Grant(url: resolved.url)
        disk.accessURL = resolved.url
    }

    /// Asks for a folder to look at. The panel is the grant: there is no way
    /// to obtain one without it, and the wording says what it is for before it
    /// opens.
    func requestAccess(for disk: Disk, wholeDisk: Bool) {
        guard let volumeURL = disk.volume.url else { return }
        let suggestion = wholeDisk ? volumeURL : (disk.volume.isRoot ? homeFolder() : volumeURL)
        guard let url = FolderAccess.request(
            startingAt: suggestion,
            message: "Choose what DiskBop may look through on \(disk.volume.name). "
                + "It reads names, sizes and dates — never the contents of your files."
        ) else { return }

        disk.grant?.release()
        disk.grant = FolderAccess.Grant(url: url)
        disk.accessURL = url
        disk.bookmark = FolderAccess.bookmark(for: url)
        disk.isWatching = true
        saveRecords()
        Task { await scan(disk) }
    }

    private func homeFolder() -> URL {
        URL(filePath: NSHomeDirectory())
    }

    // MARK: - Moving things to the Trash

    /// Asks for one or more items to be moved to the Trash.
    ///
    /// Nothing is moved here. With confirmation on — which is the default —
    /// this only puts the request on screen; with it off it goes straight
    /// through, because someone who turned that switch off did it on purpose
    /// and the Trash is still the undo.
    func requestTrash(_ nodes: [Int32]) {
        // A disk map is a list of someone else's files. There is nothing here
        // to move, and offering to would be a lie.
        guard let disk = selectedDisk, !disk.isMap, let inventory = disk.inventory else { return }
        let items = ReviewSelection.items(for: nodes, in: inventory)
        guard !items.isEmpty else { return }
        if settings.confirmsBeforeTrash {
            pendingTrash = items
            pendingTrashDisk = disk.identity
        } else {
            Task { await moveToTrash(items) }
        }
    }

    func confirmPendingTrash() {
        let items = pendingTrash
        let owner = pendingTrashDisk
        cancelPendingTrash()
        // The disk moved out from under the question. Nothing happens, which
        // is the only safe answer: the files belong to one disk and the
        // bookkeeping would land on another.
        guard !items.isEmpty, owner == selectedDisk?.identity else { return }
        Task { await moveToTrash(items) }
    }

    func cancelPendingTrash() {
        pendingTrash = []
        pendingTrashDisk = nil
    }

    /// The one place anything actually moves.
    func moveToTrash(_ items: [ReviewSelection.Item]) async {
        guard let disk = selectedDisk, !disk.isMap, !isTrashing else { return }
        isTrashing = true
        defer { isTrashing = false }

        let outcome = await TrashService.move(items)
        lastOutcome = outcome
        let moved = Set(outcome.moved)
        let now = Date()
        // Told apart from a file that merely vanished, because "DiskBop moved
        // this to the Trash for you" is a different answer to "where did it
        // go" than "it disappeared".
        record(items.filter { moved.contains($0.path) }.map { item in
            FileChange(
                noticedAt: now,
                previousCheck: disk.lastCheckedAt ?? now,
                operation: .trashed,
                fileID: item.fileID,
                parentFileID: 0,
                name: item.name,
                path: item.path,
                allocatedSize: item.allocated,
                modified: item.modified
            )
        }, for: disk)
        for item in items where moved.contains(item.path) {
            review.remove(item)
        }
        await absorb(outcome, for: disk)
    }

    /// Brings a disk back into line after items were moved to the Trash.
    ///
    /// The folders they came out of are marked changed and re-read, which is
    /// the same path a change from anywhere else takes — so the list updates
    /// at once instead of waiting for a watcher that may not be running, and
    /// the totals above them come down by exactly what left.
    func absorb(_ outcome: TrashOutcome, for disk: Disk) async {
        await refreshCapacity(of: disk)
        guard !outcome.moved.isEmpty, disk.inventory != nil else { return }
        let folders = Set(outcome.moved.map { URL(filePath: $0).deletingLastPathComponent().path })
        pendingChanges[disk.identity, default: []].formUnion(folders)
        await applyPendingChanges(for: disk.identity)
    }

    // MARK: - Browsing and searching

    /// The two modes, and what picks between them.
    ///
    /// With no filter set, a folder is *browsed*: its contents listed, folders
    /// included, each carrying the total of everything below it. Set any
    /// filter and the same folder is *searched* instead, recursively, for
    /// files matching it. One control scheme, two questions — "what is in
    /// here" and "where are the big old things in here" — and neither goes
    /// near the filesystem.
    /// Runs the query behind the file list, on this thread.
    ///
    /// **Deliberately not off it.** Searching reads the whole index, and this
    /// was moved to a thread of its own to keep a keystroke off the one that
    /// draws — which worked, and showed the previous answer while the new one
    /// was on its way. The filter chips said "at least 954 MiB" over a list
    /// that still held a 17 MiB PDF, which is the app saying something untrue
    /// about somebody's disk; `ScreenshotTests.filteredScreen` rendered it and
    /// that is how it was caught.
    ///
    /// The number that settles it: a search of **five million entries — the
    /// largest index `Settings.maximumEntries` allows — is 23 ms**, so the
    /// worst case anybody can reach is one dropped frame per keystroke.
    /// `ThroughputTests.filterMillionEntries` keeps that figure honest. A
    /// hitch on the biggest disk there is beats a wrong list on every disk.
    func runQuery() {
        guard let disk = selectedDisk, let inventory = disk.inventory else {
            results = .none
            trail = [0]
            return
        }
        // The floor and hidden files are settings, not controls: they belong
        // to the person rather than to this particular look at this disk.
        query.minimumVisibleBytes = settings.minimumVisibleBytes
        query.includeHidden = settings.showsHiddenFiles
        if query.isSearching {
            results = InventoryQuery.run(
                query,
                on: inventory,
                twins: query.elsewhere == .any ? nil : twinIndex,
                disk: disk.identity
            )
        } else {
            results = InventoryQuery.browse(
                query.scope,
                in: inventory,
                children: childIndex(for: disk, inventory: inventory),
                query: query
            )
        }
        trail = InventoryQuery.trail(to: query.scope, in: inventory)
        dropCursorIfGone()
    }

    /// A cursor pointing at a row that is no longer listed is worse than no
    /// cursor at all.
    private func dropCursorIfGone() {
        if let focusedNode, !results.nodes.contains(focusedNode) { self.focusedNode = nil }
    }

    /// Normally prebuilt when the index changes. Building it here is the
    /// fallback for the first browse after a snapshot is loaded.
    private func childIndex(for disk: Disk, inventory: Inventory) -> ChildIndex {
        if let existing = disk.childIndex { return existing }
        let built = ChildIndex(inventory)
        disk.childIndex = built
        return built
    }

    /// Goes into a folder. Files and packages are not folders to go into.
    func open(folder node: Int32) {
        guard let inventory = selectedDisk?.inventory,
              InventoryQuery.isNavigable(node, in: inventory) else { return }
        query.scope = node
        focusedNode = nil
        runQuery()
    }

    func select(_ route: Route) {
        guard route != self.route else { return }
        // A question about one disk's files has no meaning on another's.
        cancelPendingTrash()
        self.route = route
        query.scope = 0
        query.sort = settings.defaultSort
        tab = .files
        comparisonDay = nil
        runQuery()
    }
}
