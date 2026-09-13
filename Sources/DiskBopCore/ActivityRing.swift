//
//  ActivityRing.swift
//  DiskBop
//

import Foundation

/// The last ten minutes of growing and shrinking, in memory only.
///
/// This is what lets the app answer "what is happening right now" without
/// asking the disk anything: every refresh already works out what each folder
/// gained or lost, and this keeps those numbers around long enough to be worth
/// a sentence. Nothing here runs on a timer — moments are added when a refresh
/// produced some, and old ones are dropped at the same moment.
public struct ActivityRing: Sendable, Equatable {

    /// Ten minutes. Long enough to catch a download finishing, short enough
    /// that "right now" is not a lie.
    public static let window: TimeInterval = 600

    /// Below this, a folder is not worth interrupting anyone about.
    public static let threshold: Int64 = 100 * 1_048_576

    /// A cap so a pathological burst cannot grow this without bound. Ten
    /// minutes of refreshes is nowhere near it.
    public static let capacity = 512

    public struct Moment: Sendable, Equatable {
        public let path: String
        public let delta: Int64
        public let at: Date

        public init(path: String, delta: Int64, at: Date) {
            self.path = path
            self.delta = delta
            self.at = at
        }
    }

    /// What one folder did, rolled up for display.
    public struct Entry: Sendable, Equatable, Identifiable {
        public let name: String
        public let path: String
        public let delta: Int64
        public let since: Date

        public var id: String { path }
    }

    private var moments: [Moment] = []

    public init() {}

    public var isEmpty: Bool { moments.isEmpty }

    /// Files a refresh's folder deltas and forgets anything older than the
    /// window.
    public mutating func append(_ deltas: [String: Int64], at moment: Date = Date()) {
        let cutoff = moment.addingTimeInterval(-Self.window)
        moments.removeAll { $0.at < cutoff }
        for (path, delta) in deltas where delta != 0 {
            moments.append(Moment(path: path, delta: delta, at: moment))
        }
        if moments.count > Self.capacity {
            moments.removeFirst(moments.count - Self.capacity)
        }
    }

    /// Drops everything. Used when a disk stops being watched, because the
    /// strip would otherwise keep claiming something is happening on a disk
    /// nobody is reading.
    public mutating func clear() { moments.removeAll() }

    /// What is moving under `scope`, biggest first, attributed to the folder
    /// directly inside `scope` that holds it.
    ///
    /// Returns nothing when nothing crossed the threshold, which is the normal
    /// case and the reason the strip is usually not there at all.
    public func entries(under scope: String, now: Date = Date(), limit: Int = 3) -> [Entry] {
        let cutoff = now.addingTimeInterval(-Self.window)
        var totals: [String: (delta: Int64, since: Date)] = [:]
        for moment in moments where moment.at >= cutoff {
            guard let folder = Self.attribute(moment.path, to: scope) else { continue }
            let existing = totals[folder]
            totals[folder] = (
                (existing?.delta ?? 0) + moment.delta,
                min(existing?.since ?? moment.at, moment.at)
            )
        }
        let ranked = totals
            .filter { abs($0.value.delta) >= Self.threshold }
            .map { path, total in
                Entry(
                    name: path.split(separator: "/").last.map(String.init) ?? path,
                    path: path,
                    delta: total.delta,
                    since: total.since
                )
            }
            .sorted { abs($0.delta) > abs($1.delta) }
        return Array(ranked.prefix(limit))
    }

    /// "Right now: Downloads +2.1 GiB in the last 5 min · Caches +300 MiB"
    public static func sentence(_ entries: [Entry], now: Date = Date()) -> String? {
        guard let first = entries.first else { return nil }
        let elapsed = minutes(since: first.since, now: now)
        var parts = ["\(first.name) \(signed(first.delta)) in the last \(elapsed)"]
        parts.append(contentsOf: entries.dropFirst().map { "\($0.name) \(signed($0.delta))" })
        return "Right now: " + parts.joined(separator: " · ")
    }

    /// The folder directly inside `scope` that a path belongs to, or `nil` if
    /// the path is not under it at all.
    private static func attribute(_ path: String, to scope: String) -> String? {
        if path == scope { return scope }
        guard path.hasPrefix(scope.hasSuffix("/") ? scope : scope + "/") else { return nil }
        let remainder = path.dropFirst(scope.hasSuffix("/") ? scope.count : scope.count + 1)
        guard let component = remainder.split(separator: "/").first else { return scope }
        return (scope.hasSuffix("/") ? scope : scope + "/") + component
    }

    private static func signed(_ delta: Int64) -> String {
        "\(delta < 0 ? "−" : "+")\(ByteText.short(abs(delta)))"
    }

    /// "5 min", or "1 min" for anything under two.
    private static func minutes(since: Date, now: Date) -> String {
        let elapsed = max(0, now.timeIntervalSince(since))
        let count = max(1, Int((elapsed / 60).rounded()))
        return "\(count) min"
    }
}
