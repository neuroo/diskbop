//
//  Disk.swift
//  DiskBop
//

import Foundation
import DiskBopCore

/// One disk, as the window shows it.
///
/// The two freshness stamps are kept apart on purpose. `capacity.readAt` is
/// when the system was last asked how much room is left, which costs nothing
/// and can be seconds old. `filesUpdatedAt` is when the inventory was last
/// brought up to date, which is a walk of the tree. Folding them into one
/// "last updated" would make a capacity reading taken a moment ago look hours
/// stale.
@MainActor
@Observable
final class Disk: Identifiable {

    enum State: Equatable {
        /// Connected, authorised, and keeping its inventory current.
        case watching
        /// Reading free space requires no folder grant or index.
        case capacityOnly
        case updating(ScanPhase)
        /// Watching switched off, or file updates paused by the user.
        case paused
        /// Visible, but DiskBop has not been allowed to read it.
        case needsAccess
        /// Encrypted and not unlocked. No size, no file list, no claim.
        case locked
        case disconnected
        /// Somebody else's disk, as a file. Browsable, and nothing on it can
        /// be moved because it is not here.
        case map

        var isBusy: Bool { if case .updating = self { true } else { false } }
    }

    enum ScanPhase: Equatable {
        case reading(entries: Int, directory: String)
        case catchingUp
    }

    nonisolated let identity: VolumeIdentity
    var volume: DiscoveredVolume
    var isRememberedOnly = false
    var capacity: CapacityReading?
    var inventory: Inventory? {
        didSet {
            if oldValue?.revision != inventory?.revision {
                twins = nil
                invalidateTools()
            }
        }
    }

    /// Keyboard and menu callbacks can outlive their view. Carry the revision
    /// into the callback and look up its inventory only while handling the event.
    func inventory(at revision: UInt64) -> Inventory? {
        guard let inventory, inventory.revision == revision else { return nil }
        return inventory
    }

    /// Retain the small report between visits, never a second inventory.
    @ObservationIgnored var tools: (home: String, report: ToolStorage.Report)?
    @ObservationIgnored var toolTask: Task<Void, Never>?
    @ObservationIgnored var hasViewedTools = false
    var toolEstimate: ToolEstimate?
    var toolFolders: [String: String] = [:] {
        didSet { if oldValue != toolFolders { invalidateTools() } }
    }
    var filesUpdatedAt: Date?
    var lastSeen: Date

    /// Watching keeps capacity fresh and the inventory current while DiskBop
    /// runs. It is per-disk and off until asked for.
    var isWatching = false
    var isEjecting = false
    var ejectIssue: String?
    var canEject: Bool { !isMap && !isRememberedOnly && volume.canEject }
    /// File updates can be paused on their own, leaving capacity readings
    /// running: they are different costs and deserve different switches.
    var arePausedFileUpdates = false
    var waitingForMemory = false

    var phase: ScanPhase?
    @ObservationIgnored var isPassiveScan = false
    /// The speedometer. Entries a second worked out from the gap between two
    /// phase events — nothing is timed and nothing polls, so the figure moves
    /// only when the scanner has something new to say.
    private(set) var scanRate: Double?
    private var lastProgress: (at: Date, entries: Int)?
    private var scanStartedAt: Date?
    /// What the last scan did, kept until the disk's state changes again.
    private(set) var scanSummary: String?
    /// Parent-to-children for `inventory`, so opening a folder is a slice
    /// rather than a walk. Rebuilt whenever the index changes.
    var childIndex: ChildIndex?
    /// When the index was last written out, so it is not rewritten on every
    /// burst of changes.
    var indexSavedAt: Date?
    /// Thirty days of how much room this disk had, and the steadied forecast
    /// drawn from it.
    var capacityLog = CapacityLog()
    var weatherTracker = WeatherTracker()
    /// When this disk last said it was filling fast, so it says so at most
    /// once a day.
    var lastFillingFastNotice: Date?
    var lastLowSpaceNotice: Date?
    @ObservationIgnored var capacityInFlight = false
    @ObservationIgnored var wantsReconciliation = false
    @ObservationIgnored var refreshPacing = IndexUpkeep.Pacing()
    @ObservationIgnored var indexSaveTask: Task<Void, Never>?
    @ObservationIgnored var indexSaveDeferred = false
    @ObservationIgnored var replay: Task<Void, Never>?
    @ObservationIgnored var recoveryTask: Task<Void, Never>?
    @ObservationIgnored var watchID = UUID()
    @ObservationIgnored var pendingBatch: Set<String> = []
    @ObservationIgnored var lastSavedRevision: UInt64?
    @ObservationIgnored var agentIndexDate: Date?
    /// Renewing access to the same folder can keep the index unchanged.
    /// Views need the new grant to replace actions bound to the old one.
    var scopeID = UUID()
    /// The index as it was loaded at launch, and when it was written.
    ///
    /// Kept only until the first reconciliation, which is what turns it into
    /// `gap` — what changed while DiskBop was not running.
    var loadedSnapshot: DirectorySnapshot?
    var loadedAt: Date?
    /// One grouped entry for the window DiskBop was not watching.
    var gap: GapReport?
    /// The local day the last directory snapshot was taken for.
    var lastSnapshotDay: Date?
    /// An encrypted disk's history, which never reaches a file.
    var memorySnapshots: [DirectorySnapshot] = []
    /// A week of what DiskBop watched happen here.
    var changeLog = ChangeLog() {
        didSet { logRevision &+= 1 }
    }
    private(set) var logRevision: UInt64 = 0
    var historyRevision: UInt64 = 0
    @ObservationIgnored var snapshotTask: Task<Void, Never>?
    @ObservationIgnored var gapTask: Task<Void, Never>?
    @ObservationIgnored var historyLoadID = UUID()
    @ObservationIgnored var hasLoadedHistory = false
    @ObservationIgnored var hasLoadedChanges = false
    @ObservationIgnored var changeReader: Task<ChangeLog, Never>?
    /// The last ten minutes of growing and shrinking, in memory only, for the
    /// "Right now" strip.
    var activity = ActivityRing()
    /// Files on this disk that are the same file twice, once somebody has
    /// asked. In memory only: it is the answer to a question about right now,
    /// and it is made of paths.
    var duplicates: Duplicates.Report?
    var duplicateProgress: DuplicateScan.Progress?
    @ObservationIgnored var duplicateStop: ScanToken?
    var duplicateScope: Int32 = 0
    var duplicateIncludesHidden = false
    var duplicatesTakenAt: Date?
    /// The index the report was made from, so a changed index can say the
    /// report is out of date instead of quietly being wrong.
    /// Which index the duplicates report was made from.
    ///
    /// The generation, not the entry count: two states of an index can have
    /// the same number of entries — one file added and one removed, or a
    /// rescan of a tree nobody touched — and a report is a list of node
    /// numbers. Shown as current against different numbering, "Keep this one"
    /// would choose somebody else's files for the Trash.
    var duplicatesOfIndex: UInt64 = 0
    /// Set when anything on the disk changed after the report was made.
    ///
    /// The generation answers "have the node numbers moved", which a refresh
    /// deliberately does not do — so a file going to the Trash left the report
    /// still offering it. This is the other question: has what it describes
    /// changed at all.
    var duplicatesOutOfDate = false
    /// What macOS already recorded about this disk's photos and videos.
    /// Never written to disk for an encrypted one.
    var mediaTable = MediaTable() {
        didSet { mediaRevision &+= 1 }
    }
    private(set) var mediaRevision: UInt64 = 0
    @ObservationIgnored var mediaSave: Task<Void, Never>?
    /// When a photo or a video on this disk last changed, which is what the
    /// Reel rebuilds for. Everything else changing is not its business.
    var mediaUpdatedAt: Date?
    var isGatheringMedia = false
    /// How far the Spotlight query has got, and roughly how far it has to go.
    var mediaGathered = 0
    var mediaToGather = 0
    /// The query in flight, so leaving the tab can stop it.
    var mediaGatherer: SpotlightGatherer?
    @ObservationIgnored var mediaRefresh: ScanToken?
    @ObservationIgnored var readToken: ScanToken?
    /// This disk's fingerprints, for finding the same file elsewhere. Built
    /// off the main thread and dropped whenever the index changes.
    var twins: Twins.Table?
    /// When the last refresh looked, so the next one can say what window a
    /// change fell in.
    var lastCheckedAt: Date?
    /// "Received 412 items from Macintosh HD on 14 September", until the next
    /// offload replaces it.
    var receivedNote: String?
    /// "blue one, top drawer". Which drawer this disk is in, in the owner's
    /// own words — the one thing no amount of scanning can work out.
    var note: String = ""
    /// Folder path to the room it was given, in bytes.
    var allowances: [String: Int64] = [:]
    /// Which allowances were over the line at the last refresh. Kept so a
    /// folder sitting on its limit cannot make the card flap.
    var overAllowances: Set<String> = []
    /// When this disk last said a folder went over, so it says so at most
    /// once a day.
    var lastAllowanceNotice: Date?
    var accessURL: URL?
    var bookmark: Data?
    /// Where the last offload to this disk was put, so the next one can offer
    /// the same folder rather than asking again.
    var offloadBookmark: Data?
    var failure: String?
    /// True when the last scan stopped at the limit in Settings rather than at
    /// the end of the disk. Not a failure — there is a real index of part of a
    /// disk here — so it is said in the scope line beside the coverage, not in
    /// `failure`.
    var stoppedAtEntryLimit = false

    /// Held for as long as the app has permission to read the folder.
    var grant: FolderAccess.Grant?
    var watcher: FileWatcher?
    var scanToken: ScanToken?

    nonisolated var id: VolumeIdentity { identity }

    init(volume: DiscoveredVolume, lastSeen: Date = Date()) {
        self.identity = volume.identity
        self.volume = volume
        self.lastSeen = lastSeen
    }

    /// Set when this disk came from a `.diskbop` file rather than from a
    /// volume. Everything destructive checks it.
    var mapEnvelope: DiskMap.Envelope?

    var isMap: Bool { mapEnvelope != nil }

    func cancelIndexSave() {
        indexSaveTask?.cancel()
        indexSaveTask = nil
        indexSaveDeferred = false
    }

    // MARK: - The speedometer

    /// Starts the clock. Called when a scan begins, not when one is asked for.
    func clearScanSummary() {
        scanSummary = nil
        scanRate = nil
        scanStartedAt = nil
        lastProgress = nil
    }

    func beginScan(at moment: Date = Date()) {
        scanStartedAt = moment
        lastProgress = (moment, 0)
        scanRate = nil
        scanSummary = nil
    }

    /// One progress event from the scanner.
    func noteProgress(entries: Int, at moment: Date = Date()) {
        defer { lastProgress = (moment, entries) }
        guard let last = lastProgress else { return }
        let elapsed = moment.timeIntervalSince(last.at)
        // Two events in the same instant say nothing about a rate.
        guard elapsed > 0.05, entries > last.entries else { return }
        let rate = Double(entries - last.entries) / elapsed
        // Smoothed a little, because a directory of ten thousand small files
        // followed by one of four makes an honest instantaneous figure jump
        // about too much to read.
        scanRate = scanRate.map { $0 * 0.6 + rate * 0.4 } ?? rate
    }

    /// Ends it, leaving the sentence the header shows afterwards.
    func endScan(entries: Int, at moment: Date = Date()) {
        defer {
            scanStartedAt = nil
            lastProgress = nil
            scanRate = nil
        }
        guard let started = scanStartedAt, entries > 0 else { return }
        let elapsed = max(0.001, moment.timeIntervalSince(started))
        scanSummary = "Read \(entries.formatted()) items in "
            + "\(elapsed.formatted(.number.precision(.fractionLength(2)))) s"
    }

    /// "1,940,000 entries/s · 412,000 read" while a scan runs, and what it did
    /// once it has finished.
    var speedometer: String? {
        guard case .reading(let entries, _) = phase else { return scanSummary }
        guard let scanRate, scanRate > 0 else { return "\(entries.formatted()) read" }
        return "\(Int(scanRate).formatted()) entries/s · \(entries.formatted()) read"
    }

    /// Every allowance measured against the current index.
    var allowanceReadings: [Allowances.Reading] {
        guard !allowances.isEmpty, let inventory, let childIndex else { return [] }
        return Allowances.readings(for: allowances, in: inventory, children: childIndex)
    }

    var state: State {
        if isMap { return .map }
        // Connection first: a disk that was being read when it was unplugged
        // is disconnected, not busy, and reporting it busy leaves the window
        // with no way back.
        if volume.isEncrypted, !volume.isMounted, !isRememberedOnly { return .locked }
        if !volume.isMounted { return .disconnected }
        if let phase { return .updating(phase) }
        if accessURL == nil { return isWatching ? .capacityOnly : .needsAccess }
        if waitingForMemory || arePausedFileUpdates || !isWatching { return .paused }
        return .watching
    }

    /// What the capacity line says, and how sure it is. A disconnected disk
    /// keeps its last reading with the date it was taken, because "684 GB
    /// available when last connected" is useful and "unknown" is not.
    /// The forecast as it should be shown — steadied, and never claimed to be
    /// current for a disk that is not here.
    var weather: Weather { weatherTracker.shown }

    var weatherSentence: String? {
        guard case .locked = state else {
            guard let sentence = weather.sentence else { return nil }
            guard volume.isMounted else {
                return "\(sentence) As of \(Self.dayFormatter.string(from: lastSeen))."
            }
            return sentence
        }
        // A locked disk has no readings and makes no claim.
        return nil
    }

    var capacityPhrase: String {
        guard let capacity else {
            return volume.isEncrypted ? "Unlock to see available space" : "Space not checked yet"
        }
        return "\(ByteText.short(capacity.available)) available"
    }

    /// A disconnected disk keeps its last reading, with the date it was taken
    /// on the line below — "684 GB available" and "when it was last connected,
    /// 10 Sep" say more together than either does alone, and neither pretends
    /// to be current.
    var spaceFreshness: String? {
        switch state {
        case .locked: nil
        case .disconnected: "When last connected, \(Self.dayFormatter.string(from: lastSeen))"
        default: capacity.map { "Space checked \(Freshness(since: $0.readAt).phrase)" }
                ?? "Space not checked yet"
        }
    }

    var filesFreshness: String? {
        if case .updating(.reading(let entries, _)) = state {
            return "Updating files… \(entries.formatted()) so far"
        }
        if case .updating(.catchingUp) = state { return "Catching up…" }
        guard let filesUpdatedAt else { return nil }
        return "Files updated \(Freshness(since: filesUpdatedAt).phrase)"
    }

    var scopeLabel: String? {
        guard volume.isMounted, let accessURL else { return nil }
        return hasDiskAccess ? "Whole disk" : "Only \(accessURL.lastPathComponent)"
    }

    /// Never implies whole-disk coverage when only a folder was authorised.
    var scopeNote: String? {
        guard accessURL != nil, let inventory else { return nil }
        // With the disk unmounted there is no volume URL to compare against,
        // so the scope is genuinely unknown — and "Only Studio drive" is a
        // worse answer than not claiming a scope at all.
        var parts: [String] = []
        if let scopeLabel { parts.append(scopeLabel) }
        if !inventory.unreadable.isEmpty {
            let count = inventory.unreadable.count
            parts.append("\(count) folder\(count == 1 ? "" : "s") could not be read")
        }
        // Said in the number somebody would recognise from the setting they
        // would have to change, rather than as "partly covered".
        if stoppedAtEntryLimit {
            parts.append("stopped at \(inventory.liveCount.formatted()) items — "
                + "the limit is in Settings")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: - Maps

    /// "Disk map from Dad's Mac · saved 12 September 2026"
    var mapSubtitle: String? {
        guard let envelope = mapEnvelope else { return nil }
        return "Disk map from \(envelope.from) · saved "
            + "\(Self.longDayFormatter.string(from: envelope.savedAt))"
    }

    /// "18.4 GiB free of 256 GB when it was saved"
    var mapCapacityLine: String? {
        guard let envelope = mapEnvelope else { return nil }
        return "\(ByteText.short(envelope.available)) free of \(ByteText.short(envelope.total)) "
            + "when it was saved"
    }

    /// A map old enough that what it says has probably stopped being true.
    var mapAgeBanner: String? { mapEnvelope?.agePhrase() }

    private static let longDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "d MMMM yyyy"
        return formatter
    }()

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "d MMM"
        return formatter
    }()
}

/// What changed while DiskBop was not running.
///
/// It carries a range, never a point in time: the app was not there, so
/// the only honest answer is "between when the index was written and when it
/// was read again" (rule 8).
struct GapReport: Sendable, Equatable {
    var from: Date
    var to: Date
    var changes: [InventoryDiff.FolderChange]
    var bytesAdded: Int64
    var bytesRemoved: Int64
    var affected: Int?
    var partial = false

    var isEmpty: Bool { changes.isEmpty && bytesAdded == 0 && bytesRemoved == 0 }

    /// "Changed while DiskBop wasn't running, between Tue 6:10 pm and Wed 9:02 am"
    var sentence: String {
        "Changed while DiskBop wasn't running, between \(Self.moment.string(from: from)) "
            + "and \(Self.moment.string(from: to))"
    }

    private static let moment: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE h:mm a"
        return formatter
    }()
}

/// A `DiskRecord` made from a live disk, and a card made back out of one.
/// The shape itself is in DiskBopCore, where the agent can read it too.
extension DiskRecord {

    @MainActor
    init(_ disk: Disk) {
        self.init(
            identity: disk.identity,
            name: disk.volume.name,
            subtitle: disk.volume.subtitle,
            mediaKind: disk.volume.mediaKind,
            isEncrypted: disk.volume.isEncrypted,
            capacity: disk.capacity,
            lastSeen: disk.lastSeen,
            filesUpdatedAt: disk.filesUpdatedAt,
            isWatching: disk.isWatching,
            bookmark: disk.bookmark,
            offloadBookmark: disk.offloadBookmark,
            note: disk.note.isEmpty ? nil : disk.note,
            allowances: disk.volume.isEncrypted || disk.allowances.isEmpty ? nil : disk.allowances
        )
        toolFolders = disk.volume.isEncrypted || disk.toolFolders.isEmpty ? nil : disk.toolFolders
        fileUpdates = disk.arePausedFileUpdates ? .paused : nil
        lastFillingFastNotice = disk.lastFillingFastNotice
        lastLowSpaceNotice = disk.lastLowSpaceNotice
    }

    /// The card for a disk that is not here. It carries what was true when it
    /// was last connected, labelled as such.
    @MainActor
    func rememberedDisk() -> Disk {
        let volume = DiscoveredVolume(
            identity: identity,
            url: nil,
            name: name,
            connection: subtitle.hasPrefix("Internal") ? .internalDisk : .external,
            mediaKind: mediaKind,
            format: "",
            isReadOnly: false,
            isEncrypted: isEncrypted,
            isRoot: false
        )
        let disk = Disk(volume: volume, lastSeen: lastSeen)
        disk.capacity = capacity
        disk.filesUpdatedAt = filesUpdatedAt
        disk.isRememberedOnly = true
        disk.isWatching = isWatching
        disk.arePausedFileUpdates = fileUpdates == .paused
        disk.lastFillingFastNotice = lastFillingFastNotice
        disk.lastLowSpaceNotice = lastLowSpaceNotice
        disk.bookmark = bookmark
        disk.offloadBookmark = offloadBookmark
        disk.note = note ?? ""
        disk.allowances = isEncrypted ? [:] : allowances ?? [:]
        disk.toolFolders = isEncrypted ? [:] : toolFolders ?? [:]
        return disk
    }
}
