//
//  ChildLookup.swift
//  DiskBopCore
//

extension ChildIndex {
    /// Resolve a batch by walking each shared directory once. The request
    /// table scales with the batch, never with the number of siblings in a
    /// directory. A short signature only narrows possible matches. Always
    /// check the exact UTF-8 spelling before accepting a path.
    public func resolve(paths: [String], in index: Inventory) -> [String: Int32] {
        guard !paths.isEmpty, accounts(for: index), !index.isEmpty else { return [:] }
        if paths.count < 5 { return lookupFew(paths, in: index) }
        let root = index.rootPath
        let prefix = root == "/" ? "/" : root + "/"
        var frontier: [Int32: [Step]] = [:]
        var result: [String: Int32] = [:]
        for (position, path) in paths.enumerated() {
            if position & 1023 == 0, Task.isCancelled { return [:] }
            if path == root || path == prefix { result[path] = 0; continue }
            guard path.hasPrefix(prefix) else { continue }
            let rest = path.dropFirst(prefix.count)
            guard !rest.isEmpty, rest.first != "/" else { continue }
            frontier[0, default: []].append(Step(position: position, rest: rest))
        }

        while let (folder, steps) = frontier.popFirst() {
            if Task.isCancelled { return [:] }
            let found = matches(steps, below: folder, in: index)
            for step in steps {
                guard let next = found[step.component] else { continue }
                if let rest = step.next {
                    frontier[next, default: []].append(rest)
                } else {
                    result[paths[step.position]] = next
                }
            }
        }
        return result
    }

    private func lookupFew(_ paths: [String], in index: Inventory) -> [String: Int32] {
        var result: [String: Int32] = [:]
        for path in paths { result[path] = node(for: path, in: index) }
        return result
    }

    private struct Step {
        let position: Int
        let rest: Substring

        var component: Substring { rest.prefix { $0 != "/" } }

        var next: Self? {
            guard let slash = rest.firstIndex(of: "/") else { return nil }
            let rest = rest[rest.index(after: slash)...]
            return rest.isEmpty ? nil : Self(position: position, rest: rest)
        }
    }

    private func matches(
        _ steps: [Step], below folder: Int32, in index: Inventory
    ) -> [Substring: Int32] {
        var wanted: [Substring: [UInt8]] = [:]
        for step in steps {
            let name = step.component
            if !name.isEmpty, wanted[name] == nil { wanted[name] = Array(name.utf8) }
        }
        guard !wanted.isEmpty else { return [:] }
        let siblings = children(of: folder)
        var matches: [Substring: Int32] = [:]
        if wanted.count < 3 || siblings.count < 16 {
            for (name, bytes) in wanted {
                matches[name] = siblings.first { child in
                    !index.flags(of: Int(child)).contains(.removed) && index.nameMatches(Int(child), bytes)
                }
            }
            return matches
        }

        return hashedMatches(wanted, in: index, siblings: siblings)
    }

    private func hashedMatches(
        _ wanted: [Substring: [UInt8]], in index: Inventory, siblings: ArraySlice<Int32>
    ) -> [Substring: Int32] {
        var matches: [Substring: Int32] = [:]
        // A small bitset filters non-matches before a dictionary
        // lookup. Verify the complete name even when signatures match.
        var bits = [UInt64](repeating: 0, count: 1_024)
        var keys: [Int: [Substring]] = [:]
        for (name, bytes) in wanted {
            let hash = bytes.withUnsafeBufferPointer { Self.key($0, start: 0, count: $0.count) }
            bits[(hash >> 6) & 1_023] |= 1 << (hash & 63)
            keys[hash, default: []].append(name)
        }
        index.withColumns { columns in
            for child in siblings {
                let node = Int(child)
                if node & 8191 == 0, Task.isCancelled { return }
                if columns.flags[node] & Inventory.Flags.removed.rawValue != 0 { continue }
                let hash = Self.key(
                    columns.nameBytes,
                    start: Int(columns.nameOffset[node]),
                    count: Int(columns.nameLength[node])
                )
                guard bits[(hash >> 6) & 1_023] & (1 << (hash & 63)) != 0,
                      let choices = keys[hash] else { continue }
                for name in choices {
                    if let bytes = wanted[name], index.nameMatches(node, bytes) {
                        matches[name] = child
                        break
                    }
                }
                if matches.count == wanted.count { return }
            }
        }
        return matches
    }

    private static func key(_ bytes: UnsafeBufferPointer<UInt8>, start: Int, count: Int) -> Int {
        // Fold the complete name in machine words. Short components
        // take a byte path. This key is local to this one sibling scan.
        let buffer = UnsafeRawBufferPointer(bytes)
        let factor: UInt64 = 0x9E37_79B9_7F4A_7C15
        var hash = UInt64(count)
        var offset = 0
        while offset + 8 <= count {
            hash = (hash ^ buffer.loadUnaligned(fromByteOffset: start + offset, as: UInt64.self)) &* factor
            offset += 8
        }
        while offset < count {
            hash = (hash ^ UInt64(bytes[start + offset])) &* factor
            offset += 1
        }
        return Int(truncatingIfNeeded: hash ^ (hash >> 32))
    }
}
