//
//  ScanOptions.swift
//  DiskBopCore
//

import Foundation

/// What the volume is stored on, which decides how many directories may be
/// read at once. Detected from the device rather than guessed from whether it
/// is external: an external SSD behaves nothing like an external hard disk.
public enum MediaKind: String, Sendable, Codable {
    case solidState
    case rotational
    case network
    case unknown

    public var label: String {
        switch self {
        case .solidState: "Solid state"
        case .rotational: "Hard disk"
        case .network: "Network"
        case .unknown: "Unknown"
        }
    }
}

public struct ScanOptions: Sendable {
    /// Threads reading directories. One is not a limitation on a hard disk,
    /// it is the fast answer: several readers on one head turn a sequential
    /// walk into a seek storm.
    public var workerCount: Int
    /// Bytes handed to each `getattrlistbulk` call. Larger means fewer
    /// syscalls and more entries per call, until the buffer stops fitting in
    /// cache.
    public var bufferBytes: Int
    public var includeHidden: Bool
    /// Off by default. Another volume mounted inside this one is its own disk
    /// with its own capacity, and counting it here would attribute its
    /// contents to the wrong place.
    public var crossMountPoints: Bool
    /// Retained for grafts. On a scan of /, the Data mount aliases folders
    /// already available through the normal startup disk hierarchy.
    var avoidsDataMirror = false

    func scoped(to path: String) -> Self {
        var options = self
        if path == "/", !crossMountPoints { options.avoidsDataMirror = true }
        return options
    }
    /// A ceiling on entries, so an enormous scope degrades into a stated
    /// partial result rather than into memory pressure.
    public var maximumEntries: Int
    /// Passive watch work yields to a user-initiated scan. Keep the app's
    /// incremental updates at utility QoS so a busy Mac can still finish
    /// refreshing a visible list. Only the login helper is truly background.
    public var isPassive = false
    public var isBackgroundAgent = false
    /// Turn off full path materialization when no consumer needs a change log.
    public var recordsChanges = true
    public var quality: QualityOfService {
        if isBackgroundAgent { return .background }
        return isPassive ? .utility : .userInitiated
    }
    /// Whether a scan should find out each entry's inode and how many names
    /// point at it.
    ///
    /// Only the reference engine reads this — the fast engine gets both out of
    /// the syscall it is already making, for nothing. There it is an `lstat`
    /// per entry, which is why it is asked for rather than assumed: the
    /// speed comparison with that engine omits it. The live fallback
    /// requests identities to account for links and recheck Trash items.
    public var wantsIdentity = false

    public init(
        workerCount: Int = 4,
        bufferBytes: Int = 256 * 1024,
        includeHidden: Bool = true,
        crossMountPoints: Bool = false,
        maximumEntries: Int = 5_000_000
    ) {
        self.workerCount = max(1, workerCount)
        self.bufferBytes = max(16 * 1024, bufferBytes)
        self.includeHidden = includeHidden
        self.crossMountPoints = crossMountPoints
        self.maximumEntries = maximumEntries
    }

    /// How hard to work the disk.
    ///
    /// `automatic` is right for everyone and is the default. The other two
    /// exist because "it is my Mac and I know what I am doing" is a reasonable
    /// thing for someone to say — but neither overrides what the media can
    /// actually do: several readers on one spinning head turn a sequential
    /// walk into a seek storm, so a hard disk stays near one worker whatever
    /// is asked for.
    public enum Intensity: String, Sendable, Codable, CaseIterable {
        case gentle
        case automatic
        case full

        public var label: String {
            switch self {
            case .gentle: "Gentle — one folder at a time"
            case .automatic: "Automatic — match the disk"
            case .full: "Full speed — use more cores"
            }
        }
    }

    /// Starting points, not measured optima. `Scripts/benchmark.sh` compares
    /// worker counts on real media; change these from its output, not from a
    /// guess.
    public static func recommended(for media: MediaKind, intensity: Intensity) -> Self {
        var options = recommended(for: media)
        switch intensity {
        case .automatic:
            return options
        case .gentle:
            options.workerCount = 1
        case .full:
            // A spinning disk is not made faster by asking more of it.
            options.workerCount = media == .rotational
                ? 1
                : max(options.workerCount, min(8, ProcessInfo.processInfo.activeProcessorCount))
        }
        return options
    }

    public static func recommended(for media: MediaKind) -> Self {
        switch media {
        case .rotational:
            Self(workerCount: 1, bufferBytes: 512 * 1024)
        case .solidState:
            Self(workerCount: min(4, ProcessInfo.processInfo.activeProcessorCount))
        case .network:
            Self(workerCount: 2, bufferBytes: 128 * 1024)
        case .unknown:
            Self(workerCount: min(2, ProcessInfo.processInfo.activeProcessorCount))
        }
    }
}

/// Cancellation that a blocking read can see. Checked between buffers, so a
/// cancel is acknowledged promptly while a read already inside the kernel
/// still has to come back on its own.
/// A flag one piece of work can watch while another decides to stop it.
///
/// Used by every long thing in DiskBop: a scan, a refresh, reading dates out
/// of files, hashing for duplicates, and copying to another disk. There was a
/// second class of exactly this shape in the app called `StopBox`, which is
/// two spellings of one idea in the place where getting it wrong means a
/// button that does not work.
public final class ScanToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    private let parent: ScanToken?

    public init() { parent = nil }

    /// The entry limit can stop a graft independently of the outer refresh.
    init(following parent: ScanToken) { self.parent = parent }

    public func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    public var isCancelled: Bool {
        lock.lock()
        let stopped = cancelled
        lock.unlock()
        return stopped || parent?.isCancelled == true
    }
}

public struct ScanStatistics: Sendable {
    public var entries = 0
    public var directories = 0
    public var bulkCalls = 0
    public var duration: TimeInterval = 0
    public var workerCount = 1
    public var engine = "bulk"

    /// Entries per second, the figure worth comparing between engines.
    public var throughput: Double { duration > 0 ? Double(entries) / duration : 0 }
}

/// Progress while a scan runs, so the window can show real counts instead of
/// an invented percentage. There is no honest completion estimate: the size of
/// a tree is not known until it has been walked.
public struct ScanProgress: Sendable {
    public var entries: Int
    public var directories: Int
    public var allocatedBytes: Int64
    public var currentDirectory: String
}

public struct ScanResult: Sendable {
    public let inventory: Inventory
    public let statistics: ScanStatistics
    public let wasCancelled: Bool
    /// True when `maximumEntries` stopped the walk. The result is real as far
    /// as it goes and must never be presented as complete.
    public let reachedEntryLimit: Bool

    /// Whether there is an index here worth keeping.
    ///
    /// Stopping at `maximumEntries` cancels the scan token — that is how the
    /// walk is stopped — so `wasCancelled` is true for both "somebody cancelled
    /// this" and "this disk is bigger than the limit". Callers that tested the
    /// one flag discarded the second case, which is the one that has an index
    /// in it. Ask this instead.
    public var isUsable: Bool { !wasCancelled || reachedEntryLimit }
}

/// Throttles progress so a scan cannot spend its time telling the window about
/// itself. Eight reports a second looks continuous and costs nothing.
struct ProgressReporter {
    let handler: (@Sendable (ScanProgress) -> Void)?
    private var last = DispatchTime.now()
    private static let interval: UInt64 = 125_000_000

    init(_ handler: (@Sendable (ScanProgress) -> Void)?) {
        self.handler = handler
    }

    mutating func report(_ storage: InventoryStorage, directory: @autoclosure () -> String) {
        guard let handler else { return }
        let now = DispatchTime.now()
        guard now.uptimeNanoseconds - last.uptimeNanoseconds > Self.interval else { return }
        last = now
        handler(ScanProgress(
            entries: storage.count - 1,
            directories: storage.directoryCount,
            allocatedBytes: storage.allocatedSoFar,
            currentDirectory: directory()
        ))
    }
}
