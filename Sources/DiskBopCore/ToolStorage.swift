//
//  ToolStorage.swift
//  DiskBopCore
//

import Foundation

/// A read-only view over the same inventory as Files. Tool folders stay visible
/// here even when Files hides dot directories.
public enum ToolStorage {
    public enum Kind: String, Sendable, CaseIterable {
        case cache = "Caches"
        case logs = "Logs"
        case history = "Sessions & history"
        case work = "Worktrees & workspaces"
        case personal = "Memories & backups"
        case models = "Models & datasets"
        case extensions = "Extensions & skills"
        case runtime = "Runtimes & virtual machines"
        case installation = "Installed apps & tools"
        case settings = "Settings & accounts"
        case state = "Databases & local state"
        case project = "Project data"
        case other = "Other app data"

        public var summary: String {
            switch self {
            case .cache: "Apps may download or rebuild these files."
            case .logs: "Logs can help diagnose problems."
            case .history: "Removing these files can break conversation history."
            case .work: "Worktrees may contain uncommitted changes. Manage them in the app."
            case .personal: "Includes attachments, personal content and files needed for recovery."
            case .models: "Manage downloads in the app. Models can share data."
            case .extensions: "Manage installed tools, plugins and instructions in the app."
            case .runtime: "The app may need these to run tasks or access local environments."
            case .installation: "Use the app or package manager to update or uninstall these tools."
            case .settings: "These files can contain sign-in details, preferences and permissions."
            case .state: "Editing app databases or their supporting files can damage saved work."
            case .project: "These files may be part of a project."
            case .other: "Can include settings, databases and local app state."
            }
        }
    }

    public struct Location: Identifiable, Sendable, Equatable {
        public let node: Int32
        public let kind: Kind
        public let owner: String
        public let bytes: Int64
        public let canReview: Bool
        let revision: UInt64
        let count: Int

        public var id: Int32 { node }
    }

    public struct Tool: Identifiable, Sendable {
        public let name: String
        public let locations: [Location]
        public let bytes: Int64
        /// Present when grouped by data type instead of by tool.
        public let kind: Kind?
        public let counts: [Kind: Int]
        public let totals: [Kind: Int64]
        public let canReview: Bool
        private let positions: [Kind: [Int32]]
        public var id: String { kind == nil ? name : "type/" + name }

        init(name: String, locations: [Location], kind: Kind? = nil) {
            self.name = name
            self.kind = kind
            self.locations = locations.sorted { lhs, rhs in
                lhs.bytes == rhs.bytes ? lhs.node < rhs.node : lhs.bytes > rhs.bytes
            }
            var positions: [Kind: [Int32]] = [:]
            var totals: [Kind: Int64] = [:]
            var review = false
            for (offset, item) in self.locations.enumerated() {
                if kind == nil { positions[item.kind, default: []].append(Int32(offset)) }
                totals[item.kind, default: 0] += item.bytes
                review = review || item.canReview
            }
            counts = kind.map { [$0: locations.count] } ?? positions.mapValues(\.count)
            self.totals = totals
            self.positions = positions
            bytes = totals.values.reduce(0, +)
            canReview = review
        }

        public func page(kind filter: Kind?, start: Int, limit: Int) -> [Location] {
            guard start >= 0, limit > 0 else { return [] }
            guard let filter, filter != kind else { return Array(locations.dropFirst(start).prefix(limit)) }
            guard let offsets = positions[filter] else { return [] }
            return offsets.dropFirst(start).prefix(limit).map { locations[Int($0)] }
        }

        static func larger(_ lhs: Self, _ rhs: Self) -> Bool {
            lhs.bytes == rhs.bytes ? lhs.name < rhs.name : lhs.bytes > rhs.bytes
        }
    }

    public struct Report: Sendable {
        public let tools: [Tool]
        public let bytes: Int64
        public let partial: Bool

        /// Only build a second ordering if somebody switches the grouping.
        public func byType() -> [Tool] {
            var groups: [Kind: [Location]] = [:]
            for tool in tools {
                for location in tool.locations {
                    if Task.isCancelled { return [] }
                    groups[location.kind, default: []].append(location)
                }
            }
            return groups.map { Tool(name: $0.key.rawValue, locations: $0.value, kind: $0.key) }
                .sorted(by: Tool.larger)
        }
    }

    /// Rejection filter for ordinary names. The table fits in 64 KB. A
    /// signature hit still needs an exact path match before attributing bytes.
    private static let signatures: [UInt8] = {
        var table = [UInt8](repeating: 0, count: 65_536)
        for name in ToolLocations.candidates {
            let bytes = Array(name.utf8)
            table[signature(bytes.count, bytes[0], bytes[1], bytes[bytes.count - 1])] = 1
        }
        return table
    }()

    private static func signature(_ length: Int, _ first: UInt8, _ second: UInt8, _ last: UInt8) -> Int {
        (length * 1511 + Int(first) * 313 + Int(second) * 173 + Int(last)) & 0xFFFF
    }

    public static func report(
        in index: Inventory, children: ChildIndex, home: String, customFolders: [String: String] = [:]
    ) -> Report {
        guard !index.isEmpty, children.accounts(for: index) else {
            return Report(tools: [], bytes: 0, partial: true)
        }
        if StorageBoundary.isExcluded(index.rootPath) {
            return Report(tools: [], bytes: 0, partial: !index.isCompletelyCovered)
        }
        var groups: [String: [Location]] = [:]
        if let scope = ToolLocations.scope(index.rootPath, home: home) {
            collect(0, scope, in: index, children: children, to: &groups)
        } else {
            let folders = mapped(customFolders, in: index, children: children)
            if let root = folders.first, root.node == 0 {
                collect(0, root.match, in: index, children: children, to: &groups)
            } else {
                discover(in: index, children: children, home: home, mapped: folders, groups: &groups)
            }
        }
        let tools = groups.map { Tool(name: $0.key, locations: $0.value) }.sorted(by: Tool.larger)
        let bytes = tools.reduce(Int64(0)) { $0 + $1.bytes }
        return Report(tools: tools, bytes: bytes, partial: !index.isCompletelyCovered || Task.isCancelled)
    }

    /// A custom folder must be in the current inventory, outside every
    /// recognized root and outside any other user label.
    public static func acceptsFolder(
        _ path: String,
        in index: Inventory,
        children: ChildIndex,
        home: String,
        existing: [String: String]
    ) -> Bool {
        guard !StorageBoundary.isExcluded(path),
              path != "/", !home.hasPrefix(path + "/"), path != home, path != home + "/Library",
              path != home + "/Library/Application Support", path != home + "/Library/Caches",
              let node = children.node(for: path, in: index),
              InventoryQuery.isNavigable(node, in: index),
              index.flags(of: Int(node)).isDisjoint(with: [.symbolicLink, .package, .insidePackage]),
              ToolLocations.scope(path, home: home) == nil else { return false }
        return !existing.keys.contains { other in
            other == path || other.hasPrefix(path + "/") || path.hasPrefix(other + "/")
        }
    }

    private struct Mapped {
        let node: Int
        let match: ToolLocations.Match
    }

    /// A named folder can group a custom installation, never enable cleanup.
    /// Resolve the few exact paths once and merge them into the ownership pass.
    private static func mapped(
        _ folders: [String: String], in index: Inventory, children: ChildIndex
    ) -> [Mapped] {
        folders.compactMap { path, tool -> Mapped? in
            guard !tool.isEmpty, !StorageBoundary.isExcluded(path),
                  let node = children.node(for: path, in: index),
                  InventoryQuery.isNavigable(node, in: index),
                  index.flags(of: Int(node)).isDisjoint(with: [.symbolicLink, .package, .insidePackage])
            else { return nil }
            return Mapped(node: Int(node), match: ToolLocations.Match(tool, .other, split: true))
        }.sorted { $0.node < $1.node }
    }

    private static func discover(
        in index: Inventory,
        children: ChildIndex,
        home: String,
        mapped: [Mapped],
        groups: inout [String: [Location]]
    ) {
        // Parents always precede their children. State 1 skips a subtree we
        // already counted. State 2 checks editor extensions with version IDs.
        var state = [UInt8](repeating: 0, count: index.count)
        var cursor = mapped.makeIterator()
        var next = cursor.next()
        let table = signatures
        let excluded: Inventory.Flags = [.removed, .insidePackage, .symbolicLink]
        if isCollection(index.root.lastPathComponent) { state[0] = 2 }
        index.withColumns { columns in
            for node in 1..<columns.count {
                if node & 4095 == 0, Task.isCancelled { return }
                let custom = node == next?.node
                let parent = Int(columns.parent[node])
                let flags = columns.flags[node]
                if parent < 0 || state[parent] == 1 || flags & excluded.rawValue != 0 {
                    if custom { next = cursor.next() }
                    state[node] = 1
                    continue
                }
                if custom, let mapped = next {
                    next = cursor.next()
                    state[node] = 1
                    collect(node, mapped.match, in: index, children: children, to: &groups)
                    continue
                }
                if flags & Inventory.Flags.package.rawValue != 0 { state[node] = 1 }
                let length = Int(columns.nameLength[node])
                let start = Int(columns.nameOffset[node])
                guard length >= 2 else { continue }
                let first = columns.nameBytes[start]
                let second = columns.nameBytes[start + 1]
                let last = columns.nameBytes[start + length - 1]
                let folder = flags & Inventory.Flags.directory.rawValue != 0
                let identifier = signature(length, first, second, last)
                // Only model extensions are independent of their basename.
                let end = start + length
                let model = !folder && ((last | 32 == 102 && length > 5 && columns.nameBytes[end - 5] == 46)
                    || (last | 32 == 115 && length > 12 && columns.nameBytes[end - 12] == 46
                        && columns.nameBytes[end - 11] | 32 == 115))
                guard table[identifier] == 1 || model || (folder && (state[parent] == 2 ||
                    (first == 46 && second == 97 && length > 18))) else { continue }
                if folder { state[node] = folderState(index.name(of: node), previous: state[node]) }
                guard let match = ToolLocations.match(index.path(of: node), home: home, isDirectory: folder)
                else { continue }
                if flags & Inventory.Flags.package.rawValue != 0, match.kind != .installation { continue }
                state[node] = 1
                collect(node, match, in: index, children: children, to: &groups)
            }
        }
    }

    private static func folderState(_ name: String, previous: UInt8) -> UInt8 {
        if StorageBoundary.excluded.contains(name) { return 1 }
        return isCollection(name) ? 2 : previous
    }

    private static func isCollection(_ name: String) -> Bool {
        name == "extensions" || name == "globalStorage" || name == "CodingAssistant"
    }

    private static func collect(
        _ node: Int,
        _ match: ToolLocations.Match,
        in index: Inventory,
        children: ChildIndex,
        to groups: inout [String: [Location]]
    ) {
        let contents = children.children(of: Int32(node))
        if match.split && !contents.isEmpty {
            for child in contents {
                if Task.isCancelled { return }
                let position = Int(child)
                let name = index.name(of: position)
                if StorageBoundary.excluded.contains(name) { continue }
                if match.tool == "Gemini CLI", name == "antigravity", index.isDirectory(position),
                   index.flags(of: position).isDisjoint(with: [.removed, .symbolicLink, .package]) {
                    let embedded = ToolLocations.Match("Antigravity", .other, split: true)
                    collect(position, embedded, in: index, children: children, to: &groups)
                    continue
                }
                let kind = ToolLocations.category(name, in: match)
                append(position, match, kind, in: index, to: &groups)
            }
        } else {
            append(node, match, match.kind, in: index, to: &groups)
        }
    }

    private static func append(
        _ node: Int,
        _ match: ToolLocations.Match,
        _ kind: Kind,
        in index: Inventory,
        to groups: inout [String: [Location]]
    ) {
        let flags = index.flags(of: node)
        guard flags.isDisjoint(with: [.removed, .symbolicLink, .insidePackage]) else { return }
        let reviewable = match.home && (kind == .cache || kind == .logs)
            && flags.contains(.directory)
            && flags.isDisjoint(with: [.package, .incompleteSubtree, .unreadable, .dataless])
            && !index.stoppedEarly
        groups[match.tool, default: []].append(Location(
            node: Int32(node),
            kind: kind,
            owner: match.tool,
            bytes: index.allocatedSize[node],
            canReview: reviewable,
            revision: index.revision,
            count: index.count
        ))
    }
}
