//
//  WeatherAttribution.swift
//  DiskBop
//

import Foundation

/// What is doing the filling, appended to the forecast when it can be said.
///
/// A forecast says a disk is filling. The next question is always "with what",
/// and the daily snapshots already hold the answer. It is only said when one
/// folder accounts for most of it — below that threshold, naming a folder
/// would point at something that is not the reason.
public enum WeatherAttribution {

    /// The share of the growth one folder has to account for before it is
    /// worth naming. Below it, the honest answer is that it is spread out.
    public static let threshold = 0.30

    public struct Attribution: Sendable, Equatable {
        /// The folder's own name, which is what is shown.
        public let name: String?
        /// Its full path, which is what the hover says.
        public let path: String?
        public let bytes: Int64
        /// The last day the snapshots cover, when that is behind today —
        /// a disk whose file updates are paused keeps forecasting and stops
        /// attributing.
        public let upTo: Date?
        /// The folder DiskBop was allowed to look at, when it is not the whole
        /// disk: the forecast is about the disk, the attribution is only about
        /// what could be seen.
        public let scopeName: String?

        /// "Most of it: Downloads, +20 GiB this week." or
        /// "Spread across many folders."
        public var sentence: String {
            guard let name else { return spread }
            var line = "Most of it: \(name), +\(ByteText.short(bytes)) this week"
            if let scopeName { line += ", in \(scopeName)" }
            line += "."
            if let upTo { line += " Up to \(Self.day.string(from: upTo))." }
            return line
        }

        private var spread: String {
            var line = "Spread across many folders."
            if let upTo { line += " Up to \(Self.day.string(from: upTo))." }
            return line
        }

        private static let day: DateFormatter = {
            let formatter = DateFormatter()
            formatter.dateFormat = "d MMMM"
            return formatter
        }()
    }

    /// The largest grower between the oldest and newest snapshot in the window.
    ///
    /// Needs two snapshots: one is a photograph, and a photograph has no
    /// growth in it. The root is never the answer — the disk growing is what
    /// the forecast already said.
    public static func of(
        _ snapshots: [DirectorySnapshot],
        scopeName: String? = nil,
        now: Date = Date(),
        windowDays: Double = Weather.windowDays
    ) -> Attribution? {
        let cutoff = now.addingTimeInterval(-windowDays * 86_400)
        let window = snapshots.filter { $0.takenAt >= cutoff }.sorted { $0.takenAt < $1.takenAt }
        guard let first = window.first, let last = window.last, window.count >= 2 else {
            return nil
        }

        let diff = InventoryDiff(from: first, to: last)
        let grew = diff.grew.filter { !$0.name.isEmpty }

        // The disk's own growth is the denominator, not the sum of every
        // folder's: a folder and its parent both grew by the same bytes, and
        // adding them up would halve every share and say "spread across many
        // folders" about a disk with one obvious culprit.
        let disksOwn = diff.grew.first { $0.name.isEmpty }?.delta
        let total = disksOwn ?? grew.reduce(Int64(0)) { $0 + ($1.delta ?? 0) }
        guard total > 0 else { return nil }

        // And a folder is credited with what landed *in it*, not with what
        // landed in something inside it. Without this, a parent and its child
        // are tied on the same bytes and which one gets named depends on the
        // order a dictionary happened to be in.
        var childGrowth: [UInt64: Int64] = [:]
        for change in grew {
            childGrowth[change.key.parentFileID, default: 0] += change.delta ?? 0
        }
        let own = grew.map { change in
            (change: change, bytes: (change.delta ?? 0) - (childGrowth[change.key.fileID] ?? 0))
        }

        // A day behind today means the history stopped: paused file updates,
        // or a disk that has not been connected.
        let stale = Calendar.current.isDate(last.takenAt, inSameDayAs: now)
            ? nil
            : last.takenAt

        guard let biggest = own.max(by: { $0.bytes < $1.bytes }),
              biggest.bytes > 0,
              Double(biggest.bytes) / Double(total) >= threshold else {
            return Attribution(
                name: nil,
                path: nil,
                bytes: total,
                upTo: stale,
                scopeName: scopeName
            )
        }
        return Attribution(
            name: biggest.change.name,
            path: nil,
            bytes: biggest.bytes,
            upTo: stale,
            scopeName: scopeName
        )
    }
}
