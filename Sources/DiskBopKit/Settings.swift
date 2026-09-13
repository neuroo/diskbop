//
//  Settings.swift
//  DiskBop
//

import Foundation
import Observation
import DiskBopCore

/// The handful of things someone can change.
///
/// Settings live in `UserDefaults`, which the sandbox puts inside the app's
/// container. Every default here is the cautious one: DiskBop asks before it
/// moves anything, and someone who does not want to be asked has to say so.
@MainActor
@Observable
final class Settings {

    /// Whether moving something to the Trash asks first.
    ///
    /// On by default, and worth keeping on. Off is for someone who has been
    /// through this a hundred times and knows the Trash is the undo — which is
    /// why the switch says exactly that where it lives.
    var confirmsBeforeTrash: Bool {
        didSet { defaults.set(confirmsBeforeTrash, forKey: Key.confirmsBeforeTrash) }
    }

    /// Items smaller than this are left out of every list.
    ///
    /// A disk holds tens of thousands of files a few kilobytes each and nobody
    /// is hunting for them; leaving them out is what makes a folder readable.
    /// 500 KiB by default, and whatever is left out is *counted* and said so,
    /// because a list that quietly omits things is worse than a long one.
    var minimumVisibleBytes: Int64 {
        didSet { defaults.set(minimumVisibleBytes, forKey: Key.minimumVisibleBytes) }
    }

    /// The choices offered, in the units the app counts in.
    static let sizeFloors: [Int64] = [0, 64 << 10, 500 << 10, 1 << 20, 10 << 20, 100 << 20]

    /// How hard a scan works the disk. Automatic for everyone who has not
    /// thought about it, which should be almost everyone.
    var scanIntensity: ScanOptions.Intensity {
        didSet { defaults.set(scanIntensity.rawValue, forKey: Key.scanIntensity) }
    }

    /// The ceiling on entries per disk.
    ///
    /// Past it a scan stops and says so — `ScanResult.reachedEntryLimit` — so
    /// the result is a stated partial one rather than a silent short one.
    /// Raising it costs memory: about 57 bytes an entry.
    var maximumEntries: Int {
        didSet { defaults.set(maximumEntries, forKey: Key.maximumEntries) }
    }

    static let entryLimits = [1_000_000, 5_000_000, 10_000_000, 25_000_000]

    /// How often a watched internal disk's free space is re-read. External
    /// disks are never polled whatever this says: waking a sleeping drive to
    /// redraw a number nobody is looking at is the behaviour this app exists
    /// not to have.
    var capacityInterval: TimeInterval {
        didSet { defaults.set(capacityInterval, forKey: Key.capacityInterval) }
    }

    static let capacityIntervals: [TimeInterval] = [60, 300, 900, 3600]

    /// What the list is sorted by when a disk is opened.
    var defaultSort: FileQuery.Sort {
        didSet { defaults.set(defaultSort.rawValue, forKey: Key.defaultSort) }
    }

    /// Whether a disk's index is kept once the disk is unplugged.
    ///
    /// Keeping it is what makes the card useful when the disk is not here, and
    /// it costs real space — see the Storage tab, which shows exactly how
    /// much. Encrypted disks are never kept whatever this says.
    var keepsIndexesForDisconnectedDisks: Bool {
        didSet { defaults.set(keepsIndexesForDisconnectedDisks, forKey: Key.keepsIndexes) }
    }

    /// Whether DiskBop keeps a history of watched disks at all.
    ///
    /// Turning it off stops writing. It deletes nothing — *Forget all
    /// history…* beside the switch does that, because silently destroying
    /// someone's record as a side effect of a preference is not a thing an app
    /// should do.
    var keepsHistory: Bool {
        didSet { defaults.set(keepsHistory, forKey: Key.keepsHistory) }
    }

    /// One notification, when a disk enters "filling fast". Off until asked
    /// for, and permission is requested then rather than at launch.
    var notifiesWhenFillingFast: Bool {
        didSet { defaults.set(notifiesWhenFillingFast, forKey: Key.notifiesWhenFillingFast) }
    }

    /// Whether a background agent keeps watched disks' indexes current while
    /// DiskBop itself is closed.
    ///
    /// Off by default, because it is a second process that runs when the app
    /// does not, and nobody should find one of those without having asked for
    /// it. What it costs is a process sitting on FSEvents and the occasional
    /// index write; what it buys is a window that opens on a current file list
    /// instead of on a stale one with a scan starting behind it.
    var keepsIndexingWhileClosed: Bool {
        didSet { defaults.set(keepsIndexingWhileClosed, forKey: Key.keepsIndexingWhileClosed) }
    }

    /// Hidden files are off by default because most people do not have an
    /// opinion about `.DS_Store`, and the ones who do will find the switch.
    var showsHiddenFiles: Bool {
        didSet { defaults.set(showsHiddenFiles, forKey: Key.showsHiddenFiles) }
    }

    private enum Key {
        static let confirmsBeforeTrash = "confirmsBeforeTrash"
        static let showsHiddenFiles = "showsHiddenFiles"
        static let minimumVisibleBytes = "minimumVisibleBytes"
        static let scanIntensity = "scanIntensity"
        static let maximumEntries = "maximumEntries"
        static let capacityInterval = "capacityInterval"
        static let defaultSort = "defaultSort"
        static let keepsIndexes = "keepsIndexesForDisconnectedDisks"
        static let keepsHistory = "keepsHistory"
        static let notifiesWhenFillingFast = "notifiesWhenFillingFast"
        static let keepsIndexingWhileClosed = "keepsIndexingWhileClosed"
    }

    private let defaults: UserDefaults

    /// A settings store of its own, for tests and previews.
    static func temporary() -> Settings {
        Settings(defaults: UserDefaults(suiteName: "diskbop.\(UUID().uuidString)") ?? .standard)
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // `bool(forKey:)` answers false for a key that was never set, which
        // would silently turn the confirmation off on first launch. Registering
        // the defaults makes "never set" mean "the cautious answer".
        defaults.register(defaults: [
            Key.confirmsBeforeTrash: true,
            Key.showsHiddenFiles: false,
            Key.minimumVisibleBytes: 500 << 10,
            Key.scanIntensity: ScanOptions.Intensity.automatic.rawValue,
            Key.maximumEntries: 5_000_000,
            Key.capacityInterval: 300.0,
            Key.defaultSort: FileQuery.Sort.largestFirst.rawValue,
            Key.keepsIndexes: true,
            Key.keepsHistory: true,
            Key.notifiesWhenFillingFast: false,
            Key.keepsIndexingWhileClosed: false,
        ])
        confirmsBeforeTrash = defaults.bool(forKey: Key.confirmsBeforeTrash)
        showsHiddenFiles = defaults.bool(forKey: Key.showsHiddenFiles)
        minimumVisibleBytes = Int64(defaults.integer(forKey: Key.minimumVisibleBytes))
        scanIntensity = ScanOptions.Intensity(
            rawValue: defaults.string(forKey: Key.scanIntensity) ?? ""
        ) ?? .automatic
        maximumEntries = defaults.integer(forKey: Key.maximumEntries)
        capacityInterval = defaults.double(forKey: Key.capacityInterval)
        defaultSort = FileQuery.Sort(
            rawValue: defaults.string(forKey: Key.defaultSort) ?? ""
        ) ?? .largestFirst
        keepsIndexesForDisconnectedDisks = defaults.bool(forKey: Key.keepsIndexes)
        keepsHistory = defaults.bool(forKey: Key.keepsHistory)
        notifiesWhenFillingFast = defaults.bool(forKey: Key.notifiesWhenFillingFast)
        keepsIndexingWhileClosed = defaults.bool(forKey: Key.keepsIndexingWhileClosed)
    }
}
