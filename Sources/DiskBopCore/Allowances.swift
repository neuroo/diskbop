//
//  Allowances.swift
//  DiskBop
//

import Foundation

/// Envelope budgeting for disk space.
///
/// You give a folder an allowance and the app says when it is over. That is
/// the whole feature: nothing is deleted, nothing is chosen for review, and
/// going over is not an error — plenty of folders are meant to be big. It is
/// a number you asked to be told about.
public enum Allowances {

    /// Twenty per disk. Past that the card line and the sheet stop being a
    /// glance and become a spreadsheet, which is somebody else's product.
    public static let maximumPerDisk = 20

    /// The figures the sheet offers before "a custom amount", in GiB.
    public static let suggestions: [Int64] = [1, 5, 10, 20, 50, 100, 200, 500]

    /// One allowance measured against the index.
    public struct Reading: Sendable, Equatable, Identifiable {
        public let path: String
        public let limit: Int64
        /// The folder's rolled-up allocated size, or `nil` when the path no
        /// longer resolves to anything in the index.
        public let used: Int64?
        /// Set when a folder below this one could not be read, which makes
        /// `used` a floor rather than a total.
        public let isPartial: Bool
        public let node: Int32?

        public var id: String { path }
        public var isMissing: Bool { used == nil }
        public var over: Int64 { max(0, (used ?? 0) - limit) }
        public var isOver: Bool { over > 0 }

        /// The last component, which is what the folder is called.
        public var name: String {
            path.split(separator: "/").last.map(String.init) ?? path
        }

        public init(path: String, limit: Int64, used: Int64?, isPartial: Bool, node: Int32?) {
            self.path = path
            self.limit = limit
            self.used = used
            self.isPartial = isPartial
            self.node = node
        }
    }

    /// Measures every allowance against an index, ordered by how far over each
    /// one is and then by name, so the card and the sheet agree on which one
    /// matters most.
    public static func readings(
        for allowances: [String: Int64],
        in inventory: Inventory,
        children: ChildIndex
    ) -> [Reading] {
        let unreadable = Set(inventory.unreadable.map(\.node))
        // A walk that stopped at the entry limit ends the tree wherever it got
        // to, so *every* folder total in it is a floor — not only the ones
        // with an unreadable folder under them.
        let truncated = inventory.stoppedEarly
        return allowances.map { path, limit in
            guard let node = children.node(for: path, in: inventory) else {
                return Reading(path: path, limit: limit, used: nil, isPartial: false, node: nil)
            }
            let index = Int(node)
            let flags = inventory.flags(of: index)
            return Reading(
                path: path,
                limit: limit,
                used: inventory.allocatedSize[index],
                isPartial: truncated
                    || flags.contains(.incompleteSubtree)
                    || unreadable.contains(node),
                node: node
            )
        }
        .sorted { left, right in
            if left.over != right.over { return left.over > right.over }
            return left.name.localizedStandardCompare(right.name) == .orderedAscending
        }
    }

    /// Which allowances have newly crossed, given what was over last time.
    ///
    /// The 5% hysteresis is the whole reason this is a function rather than a
    /// comparison: a folder sitting exactly on its allowance would otherwise
    /// cross and uncross on every refresh, and the card would flap.
    public static func crossings(
        _ readings: [Reading],
        wereOver: Set<String>
    ) -> (over: Set<String>, newlyOver: [Reading]) {
        var over: Set<String> = []
        var newly: [Reading] = []
        for reading in readings {
            guard let used = reading.used else { continue }
            let was = wereOver.contains(reading.path)
            // Once over, it stays over until it drops 5% below the line.
            let threshold = was ? Int64(Double(reading.limit) * 0.95) : reading.limit
            guard used > threshold else { continue }
            over.insert(reading.path)
            if !was { newly.append(reading) }
        }
        return (over, newly)
    }

    /// "12 GiB of 20 GiB allowance", or what it is over by.
    public static func phrase(_ reading: Reading) -> String {
        guard let used = reading.used else { return "folder not found" }
        let at = reading.isPartial ? "at least " : ""
        if reading.isOver {
            return "over its allowance by \(at)\(ByteText.short(reading.over))"
        }
        return "\(at)\(ByteText.short(used)) of \(ByteText.short(reading.limit)) allowance"
    }

    /// The one line a disk card carries, naming the largest overage.
    public static func cardLine(_ readings: [Reading]) -> String? {
        let over = readings.filter(\.isOver)
        guard let first = over.first else { return nil }
        let sentence = "\(first.name) is over its allowance by "
            + "\(first.isPartial ? "at least " : "")\(ByteText.short(first.over))"
        return over.count > 1 ? "\(sentence) · +\(over.count - 1) more" : sentence
    }
}
