//
//  OffloadTree.swift
//  DiskBopKit
//

import Foundation
import DiskBopCore

extension Offload.Transfer {
    /// A folder or package is one decision. Refuse partial trees, other
    /// mounted disks, links, special files and cloud placeholders before a
    /// copy starts. A changed descendant anywhere keeps the original.
    private struct Entry {
        let source: URL
        let target: URL
        let stamp: Offload.Stamp
    }

    private func plan(
        _ source: URL, temporary: URL, chosen: Offload.Item
    ) throws -> [Entry] {
        let root = try Offload.Stamp(source)
        guard root.directory, root.matches(chosen) else { throw Offload.Problem.changed }
        var entries = [Entry(source: source, target: temporary, stamp: root)]
        var at = 0
        var bytes: Int64 = 0
        var newest = Inventory.unknownDate
        while at < entries.count {
            try checkCancellation()
            let entry = entries[at]
            at += 1
            if !entry.stamp.directory { continue }
            let children = try FileManager.default.contentsOfDirectory(
                at: entry.source, includingPropertiesForKeys: nil
            )
            for child in children {
                try checkCancellation()
                let stamp = try Offload.Stamp(child)
                guard stamp.volume == root.volume else { throw Offload.Problem.unsupported }
                if !stamp.directory {
                    bytes += stamp.bytes
                    newest = max(newest, Inventory.referenceSeconds(fromUnix: Int64(stamp.modified)))
                }
                let target = entry.target.appending(
                    component: child.lastPathComponent, directoryHint: .notDirectory
                )
                entries.append(Entry(source: child, target: target, stamp: stamp))
            }
        }
        guard bytes == chosen.bytes, newest == chosen.modified else { throw Offload.Problem.changed }
        return entries
    }

    func copyTree(from source: URL, to final: URL, chosen: Offload.Item) throws {
        let temporary = OffloadJournal.temporary(in: final.deletingLastPathComponent())
        let entries = try plan(source, temporary: temporary, chosen: chosen)
        var created = [(URL, Offload.Stamp)]()
        do {
            for entry in entries {
                try checkCancellation()
                if entry.stamp.directory {
                    guard mkdir(entry.target.path, 0o700) == 0 else { throw Offload.Problem.collision }
                    created.append((entry.target, try Offload.Stamp(entry.target)))
                } else {
                    let result = try copy(entry.source, to: entry.target, expected: entry.stamp)
                    created.append((entry.target, result))
                }
            }
            try verify(entries, created: created)
            try checkCancellation()
            try Offload.publish(temporary, at: final)
            journal?.finish()
        } catch {
            // Remove only the entries created by this run, from leaves up.
            // Never recursively delete an unfamiliar item in a shared folder.
            for (file, stamp) in created.reversed() {
                guard let actual = try? Offload.Stamp(file), stamp.file == actual.file,
                      stamp.volume == actual.volume else { continue }
                if stamp.directory {
                    _ = rmdir(file.path)
                } else if stamp == actual {
                    _ = unlink(file.path)
                }
            }
            throw error
        }
    }

    private func verify(_ entries: [Entry], created: [(URL, Offload.Stamp)]) throws {
        // Set dates and permissions last, after all child writes.
        for index in entries.indices.reversed() {
            try checkCancellation()
            let entry = entries[index]
            let original = try Offload.Stamp(entry.source)
            guard original == entry.stamp else { throw Offload.Problem.changed }
            let expected = created[index].1
            let current = try Offload.Stamp(entry.target)
            if entry.stamp.directory {
                guard current.directory, current.file == expected.file else {
                    throw Offload.Problem.verification
                }
                let flags = copyfile_flags_t(COPYFILE_METADATA | COPYFILE_NOFOLLOW)
                guard copyfile(entry.source.path, entry.target.path, nil, flags) == 0 else {
                    throw Offload.Problem.metadata
                }
            } else if current != expected {
                throw Offload.Problem.verification
            }
        }
    }
}
