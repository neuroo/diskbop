//
//  ToolReview.swift
//  DiskBopCore
//

import Foundation

extension ToolStorage {
    public struct Review: Sendable {
        public let nodes: [Int32]
        public let count: Int
        public let bytes: Int64
        public let hasMore: Bool
        fileprivate let sources: [Int32: Location]
        fileprivate let tools: [Int32: String]
        static let empty = Self(nodes: [], count: 0, bytes: 0, hasMore: false, sources: [:], tools: [:])

        /// Only tool roots are kept. Looking up the handful of rows visible
        /// in a picker doesn't need a dictionary of every file on disk.
        public func tool(for node: Int32, in index: Inventory) -> String? {
            guard !tools.isEmpty, node > 0, node < index.count else { return nil }
            var ancestor = index.parent[Int(node)]
            while ancestor >= 0 {
                if let name = tools[ancestor] { return name }
                ancestor = index.parent[Int(ancestor)]
            }
            return nil
        }
    }

    /// The folder is never offered for removal, so new arrivals stay in place.
    /// Rank just the page on display, even for a directory of millions.
    public static func review(
        at location: Location,
        in index: Inventory,
        children: ChildIndex,
        before cutoff: Date,
        limit: Int = 100,
        after cursor: Int32? = nil
    ) -> Review {
        var result = Candidates(limit: limit, after: cursor, in: index)
        result.add(location, in: index, children: children, before: cutoff)
        return result.finish()
    }

    /// The report already assigned each subtree to a single owner.
    /// Rank old files across every recognized app in a single bounded page.
    /// With a zero limit this is just a count and total, with no sorting.
    public static func review(
        across report: Report,
        in index: Inventory,
        children: ChildIndex,
        before cutoff: Date,
        limit: Int = 100,
        after cursor: Int32? = nil
    ) -> Review {
        var result = Candidates(limit: limit, after: cursor, in: index)
        for tool in report.tools {
            for location in tool.locations where location.canReview {
                if Task.isCancelled { return .empty }
                result.add(location, in: index, children: children, before: cutoff, tool: tool.name)
            }
        }
        return result.finish()
    }

    private struct Candidates {
        var count = 0
        var bytes: Int64 = 0
        var page: TopEntries
        var sources: [Int32: Location] = [:]
        var tools: [Int32: String] = [:]

        init(limit: Int, after cursor: Int32?, in index: Inventory) {
            page = TopEntries(limit: limit)
            page.start(after: cursor, in: index)
        }

        mutating func finish() -> Review {
            guard !Task.isCancelled else { return .empty }
            return Review(
                nodes: page.sorted(),
                count: count,
                bytes: bytes,
                hasMore: page.hasMore,
                sources: sources,
                tools: tools
            )
        }

        mutating func add(
            _ location: Location,
            in index: Inventory,
            children: ChildIndex,
            before cutoff: Date,
            tool: String? = nil
        ) {
            let root = Int(location.node)
            guard location.canReview, location.revision == index.revision, location.count == index.count,
                  children.accounts(for: index), root >= 0, root < index.count, !index.stoppedEarly,
                  index.isDirectory(root), !index.flags(of: root).contains(.removed) else { return }
            sources[location.node] = location
            tools[location.node] = tool
            let seconds = Int32(clamping: Int64(cutoff.timeIntervalSinceReferenceDate.rounded(.down)))
            let textLogs = location.kind == .logs && location.owner == "Claude"
                && index.path(of: root).split(separator: "/").contains("debug")
            var queue: [Int32] = [location.node]
            let skip: Inventory.Flags = [
                .removed, .symbolicLink, .package, .insidePackage, .unreadable, .dataless,
                .hardLinked, .duplicateLink, .sharesStorage, .hidden, .incompleteSubtree,
            ]
            while let current = queue.popLast() {
                if Task.isCancelled { return }
                for child in children.children(of: current) {
                    let node = Int(child)
                    if node & 1023 == 0, Task.isCancelled { return }
                    let flags = index.flags(of: node)
                    guard flags.isDisjoint(with: skip) else { continue }
                    if flags.contains(.directory) {
                        if !ToolLocations.isProtectedFolder(index.name(of: node)) { queue.append(child) }
                        continue
                    }
                    let size = index.allocatedSize[node]
                    guard size > 0, index.fileID[node] != 0,
                          index.modified[node] != Inventory.unknownDate, index.modified[node] < seconds,
                          ToolStorage.acceptsFile(node, in: index, kind: location.kind, textLogs: textLogs)
                    else { continue }
                    count += 1
                    bytes += size
                    page.offer(node: child, size: size)
                }
            }
        }
    }

    /// A watched folder can change while its picker is open. An incremental
    /// refresh preserves node numbers and parents. Recheck all chosen leaves
    /// and ancestors against the current metadata. A rebuild requires reopening.
    public static func unchanged(
        _ nodes: Set<Int32>, from page: Review, since old: Inventory, in current: Inventory
    ) -> Bool {
        guard nodes.isSubset(of: page.nodes), !page.sources.isEmpty,
              old.generation == current.generation, old.deviceID == current.deviceID,
              !current.stoppedEarly, old.rootPath == current.rootPath, !nodes.isEmpty else { return false }
        let unsafe: Inventory.Flags = [
            .removed, .package, .insidePackage, .unreadable, .dataless, .incompleteSubtree, .symbolicLink,
        ]
        return nodes.allSatisfy { node in
            var child = Int(node)
            guard child > 0, child < old.count, child < current.count,
                  !current.isDirectory(child), old.fileID[child] == current.fileID[child],
                  old.modified[child] == current.modified[child], old.flags[child] == current.flags[child],
                  old.logicalSize[child] == current.logicalSize[child],
                  old.allocatedSize[child] == current.allocatedSize[child] else { return false }
            while child >= 0 {
                let flags = current.flags(of: child)
                guard flags.isDisjoint(with: unsafe) else { return false }
                if let source = page.sources[Int32(child)] {
                    return source.canReview && source.revision == old.revision
                        && source.count == old.count && flags.contains(.directory)
                }
                guard !flags.contains(.hidden) else { return false }
                child = Int(current.parent[child])
            }
            return false
        }
    }

    /// Common blob suffixes can be decided on bytes alone. Other formats
    /// take the slower, more restrictive path. Never match credentials, live
    /// index files, databases, manifests, project sources or unknown formats.
    private static func acceptsFile(
        _ node: Int, in index: Inventory, kind: Kind, textLogs: Bool
    ) -> Bool {
        let start = Int(index.nameOffset[node])
        let length = Int(index.nameLength[node])
        guard length > 0, index.nameBytes[start] != 46 else { return false }
        let end = start + length
        if kind == .cache, length > 4, index.nameBytes[end - 4] == 46 {
            let code = UInt32(index.nameBytes[end - 3]) << 16 | UInt32(index.nameBytes[end - 2]) << 8
                | UInt32(index.nameBytes[end - 1])
            // Lower-case ASCII extensions .dat, .tmp and .bin.
            guard code == 0x646174 || code == 0x746D70 || code == 0x62696E else { return false }
            // The common case is a cache key. Reject state names even
            // when suffixed with a normally recognised file extension.
            if isOpaque(index.nameBytes[start..<(end - 4)]) { return true }
        }
        if kind == .cache, length >= 16 {
            if isOpaque(index.nameBytes[start..<end]) { return true }
            // Chromium stores cache blobs under <16 hex digits>_0, _1 or _s.
            if length == 18, index.nameBytes[end - 2] == 95, [48, 49, 115].contains(index.nameBytes[end - 1]),
               isOpaque(index.nameBytes[start..<(end - 2)]) { return true }
        }
        let name = index.name(of: node).lowercased()
        let prefix = name.prefix { ![".", "-", "_"].contains($0) }
        if protectedPrefixes.contains(prefix) { return false }
        if kind == .logs { return isLog(name, textLogs: textLogs) }
        if name.hasPrefix("data_") || name.hasPrefix("f_") {
            let key = name.dropFirst(name.hasPrefix("data_") ? 5 : 2)
            return !key.isEmpty && key.allSatisfy(\.isHexDigit)
        }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 2 && cacheExtensions.contains(parts[1])
    }

    private static let protectedPrefixes: Set<Substring> = [
        "auth", "credentials", "secret", "token", "password", "config", "cookies", "settings",
        "manifest", "index", "current", "state", "lock", "session", "history", "model", "transcript",
        "secrets", "credential", "tokens", "key", "keys", "private", "backup", "memory", "chat",
    ]
    private static let cacheExtensions: Set<Substring> = [
        "cache", "blob", "tmp", "vsix", "crdownload", "cached",
    ]

    private static func isOpaque(_ bytes: ArraySlice<UInt8>) -> Bool {
        guard bytes.count >= 16 else { return false }
        for byte in bytes where !(48...57).contains(byte) && !(97...102).contains(byte) {
            return false
        }
        return true
    }

    private static func isLog(_ name: String, textLogs: Bool) -> Bool {
        let base = name.hasSuffix(".gz") ? name.dropLast(3) : name[...]
        if base.hasSuffix(".log") || (textLogs && base.hasSuffix(".txt")) { return true }
        guard let dot = base.lastIndex(of: "."), base[..<dot].hasSuffix(".log") else { return false }
        let version = base[base.index(after: dot)...]
        return !version.isEmpty && version.allSatisfy(\.isNumber)
    }
}
