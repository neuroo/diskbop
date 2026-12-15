//
//  OffloadBoundaryTests.swift
//  DiskBopKitTests
//

import Foundation
import Testing
import DiskBopCore
import DiskBopFixtures
@testable import DiskBopKit

@Suite("Verified transfer boundaries")
struct OffloadBoundaryTests {
    private func item(_ source: URL, name: String) throws -> Offload.Item {
        let stamp = try Offload.Stamp(source)
        return Offload.Item(
            path: source.path,
            relativePath: name,
            bytes: stamp.bytes,
            fileID: stamp.file,
            modified: Inventory.referenceSeconds(fromUnix: Int64(stamp.modified)),
            isDirectory: false,
            device: stamp.volume
        )
    }

    private func kept(_ outcome: Offload.Outcome) {
        guard case .failed = outcome else {
            Issue.record("Unexpected transfer \(outcome)")
            return
        }
    }

    @Test("Reject a stale rename before making any changes")
    func staleRename() throws {
        var tree = try FixtureTree(name: "stale-rename")
        defer { tree.remove() }
        let source = try tree.file("source.bin", bytes: 42_000)
        let destination = try tree.directory("target")
        let chosen = try item(source, name: "source.bin")
        try Data(count: 42_000).write(to: source, options: .atomic)
        kept(Offload.move(chosen, into: destination) { _ in Issue.record("Unexpected Trash") })
        #expect(FileManager.default.fileExists(atPath: source.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty)
    }

    @Test("Reject a destination alias, invalid relative paths and escaping parents")
    func destinations() throws {
        var tree = try FixtureTree(name: "escaped-target")
        defer { tree.remove() }
        let destination = try tree.directory("target")
        let source = try tree.file("source.bin", bytes: 4_096)
        let outside = try tree.directory("other")
        let link = destination.appending(path: "alias")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        for path in ["../other/output", "/other/output", "alias/file", "a//b", ".", ""] {
            let chosen = try item(source, name: path)
            kept(Offload.move(chosen, into: destination) { _ in Issue.record("Unexpected Trash") })
        }
        let chosen = try item(source, name: "file")
        kept(Offload.move(chosen, into: link) { _ in Issue.record("Unexpected Trash") })
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
        #expect(FileManager.default.fileExists(atPath: source.path))
    }

    @Test("The temporary name and final name must both be uncontested")
    func lateCollision() throws {
        var tree = try FixtureTree(name: "copy-target")
        defer { tree.remove() }
        let destination = try tree.directory("target")
        let source = try tree.file("clip.mov", bytes: 12_000)
        let scratch = try tree.file("target/.diskbop-clip.mov.part", bytes: 30)
        let chosen = try item(source, name: "clip.mov")
        let competing = destination.appending(path: "clip.mov")
        let result = Offload.move(
            chosen,
            into: destination,
            onProgress: { _ in try? Data(count: 17).write(to: competing, options: .withoutOverwriting) },
            sameVolume: { _, _ in false },
            trash: { _ in Issue.record("Unexpected Trash") }
        )
        kept(result)
        #expect(try Data(contentsOf: competing).count == 17)
        #expect(try Data(contentsOf: scratch).count == 30)
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path).count == 2)
    }

    @Test("Mid-copy in-place change of equal length keeps the original")
    func change() throws {
        var tree = try FixtureTree(name: "transfer-change")
        defer { tree.remove() }
        let destination = try tree.directory("target")
        let source = try tree.file("clip.mov", bytes: 30_000)
        let chosen = try item(source, name: "clip.mov")
        let result = Offload.move(
            chosen,
            into: destination,
            onProgress: { _ in try? Data(repeating: 41, count: 30_000).write(to: source) },
            sameVolume: { _, _ in false },
            trash: { _ in Issue.record("Unexpected Trash") }
        )
        kept(result)
        #expect(try Data(contentsOf: source).first == 41)
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty)
    }

    @MainActor
    @Test("Folders copy as one unit and stop if a descendant cannot be checked")
    func tree() throws {
        var tree = try FixtureTree(name: "transfer-tree")
        defer { tree.remove() }
        let destination = try tree.directory("target")
        let source = try tree.directory("project")
        try tree.file("project/sub/data", bytes: 47_000)
        try tree.file("project/.hidden", bytes: 409)
        let index = try Scan.run(root: tree.root).get().inventory
        let node = try #require(ChildIndex(index).node(for: source.path, in: index))
        let items = ReviewSelection.items(for: [node], in: index)
        let prepared = try #require(Offload.prepared(items, root: index.rootPath).first)
        var moved = false
        let outcome = Offload.move(
            prepared,
            into: destination,
            sameVolume: { _, _ in false },
            trash: { _ in moved = true }
        )
        let copy = destination.appending(path: "project")
        #expect(outcome == .moved(to: copy.path) && moved)
        for name in ["sub/data", ".hidden"] {
            let original = try Data(contentsOf: source.appending(path: name))
            #expect(try Data(contentsOf: copy.appending(path: name)) == original)
        }
        try tree.symbolicLink("project/link", to: "sub/data")
        kept(Offload.move(
            prepared,
            into: destination,
            sameVolume: { _, _ in false },
            trash: { _ in Issue.record("Unexpected Trash") }
        ))
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path) == ["project"])
    }
}
