//
//  IndexUpkeep.swift
//  DiskBopCore
//

import Foundation

/// The handful of rules that keeping an index current obeys, wherever it
/// happens.
///
/// The app does this while its window is open and the background agent does it
/// while the window is shut. They have to behave identically — a disk whose
/// index is rewritten every few seconds by one of them and once a minute by
/// the other is not one behaviour with two homes, it is two behaviours — so
/// the numbers live here rather than twice.
public enum IndexUpkeep {

    /// How long changed directories are collected before they are acted on.
    ///
    /// Longer on a big disk, on purpose. Every refresh reads each dirty
    /// directory, carries deltas to the root and hands the window a new answer
    /// to draw; a busy tree produces those in bursts, and nobody perceives the
    /// difference between a folder total updating in half a second and in two.
    public static func debounce(forEntries entries: Int) -> Duration {
        .milliseconds(min(2000, max(400, entries / 1600)))
    }

    /// One clock per watched scope. A dropped event during a long scan
    /// still needs a follow-up, but must not keep the disk scanning forever.
    /// Deadlines only move after work finishes, so incoming events cannot
    /// keep postponing a queued update.
    public struct Pacing: Sendable {
        private var nextScan: ContinuousClock.Instant?
        private var nextBatch: ContinuousClock.Instant?

        public init() {}

        public mutating func finishedScan(
            entries: Int, started: ContinuousClock.Instant, now: ContinuousClock.Instant = .now
        ) {
            let elapsed = started.duration(to: now)
            let bySize = Duration.seconds(min(60, max(0, entries / 16_000)))
            let byCost = elapsed >= .seconds(2) ? elapsed * 3 : .zero
            nextScan = now.advanced(by: min(.seconds(300), max(bySize, byCost)))
            nextBatch = nil
        }

        public mutating func finishedBatch(entries: Int, now: ContinuousClock.Instant = .now) {
            // Only sustained traffic on a large index pays this delay.
            // The first event after a quiet spell uses the normal debounce.
            nextBatch = now.advanced(by: .seconds(min(10, max(0, entries / 500_000))))
        }

        public func remaining(fullScan: Bool, now: ContinuousClock.Instant = .now) -> Duration {
            guard let deadline = fullScan ? nextScan : nextBatch else { return .zero }
            return max(.zero, now.duration(to: deadline))
        }

        public func delay(entries: Int, fullScan: Bool, now: ContinuousClock.Instant = .now) -> Duration {
            max(IndexUpkeep.debounce(forEntries: entries), remaining(fullScan: fullScan, now: now))
        }
    }

    /// How often an index may be written out.
    ///
    /// Its only job is to make the next launch fast. Rewriting hundreds of
    /// megabytes on every burst of changes buys nothing and costs real disk
    /// writes.
    public static let indexSaveInterval: TimeInterval = 60

    /// Keep a bounded set while the disk is paused, scanning or busy.
    /// On overflow a single full reconciliation covers every missed path.
    public static let pendingLimit = 8_192

    public static func enqueue(
        _ directories: some Sequence<String>, into pending: inout Set<String>
    ) -> Bool {
        for path in directories {
            pending.insert(path)
            if pending.count > pendingLimit {
                pending = []
                return false
            }
        }
        return true
    }

    /// Whether a changed path is something DiskBop itself wrote.
    ///
    /// This is not a tuning matter, it is the one failure the watching design
    /// has to rule out by construction. The index for a large disk is hundreds
    /// of megabytes and lives in the app's container, which sits inside the
    /// home folder somebody is most likely to have authorised. Saving it
    /// therefore lands *inside the watched scope*, arrives back as a change,
    /// and triggers a refresh — which saves the index again. Left in, this
    /// rewrote a 273 MB file every few seconds, forever, at 1.6% of a core.
    public static func isOwnWrite(_ path: String, under own: String?) -> Bool {
        guard let own else { return false }
        return path == own || path.hasPrefix(own + "/")
    }

    /// The changed directories worth acting on: everything that is not ours.
    public static func worthRefreshing(_ paths: [String], own: String? = AppSupport.ownPath) -> [String] {
        paths.filter { !isOwnWrite($0, under: own) }
    }
}
