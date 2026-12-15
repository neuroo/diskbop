//
//  ChildLookupTests.swift
//  DiskBopCoreTests
//

import Testing
@testable import DiskBopCore
import DiskBopFixtures

@Suite("Resolve many paths")
struct ChildLookupTests {
    @Test("Exact paths, literal percent escapes and deleted files")
    func exact() throws {
        var tree = try FixtureTree(name: "resolve-children")
        defer { tree.remove() }
        for name in ["notes🪩", "résumé", "a  b", "a%2Fb", "DATA#2", "🤗/t1", "🤗/t2", "💡/📸/welcome"] {
            try tree.file(name, bytes: 42)
        }
        var index = try DirectoryScanner.scan(root: tree.root).get().inventory
        let paths = (0..<index.count).map { index.path(of: $0) }
        let root = index.rootPath
        let bad = ["//notes🪩", "/🤗//t1", "/🤗/t1//", "/../t1", "/./💡", "-wrong/notes🪩", "/missing", "/a/b"]
            .map { root + $0 } + ["", "notes🪩", "/"]
        let map = ChildIndex(index)
        for node in paths.indices {
            #expect(Inventory.normalized(index.url(of: node)) == paths[node])
        }
        let found = map.resolve(paths: paths + paths + bad + [root + "/🤗/"], in: index)
        for (node, path) in paths.enumerated() {
            #expect(found[path] == Int32(node))
            #expect(map.node(for: path, in: index) == Int32(node))
        }
        #expect(found[root + "/🤗/"] == found[root + "/🤗"])
        for path in bad {
            #expect(found[path] == nil)
            #expect(map.node(for: path, in: index) == nil)
        }
        var optional: ChildIndex? = map
        let deleted = root + "/🤗"
        let protected = root + "/résumé"
        let gone = InventoryRefresh.forget(
            paths: [deleted, protected], in: &index, children: &optional, matching: [protected: UInt64.max]
        )
        #expect(gone == 3)
        let updated = (optional ?? ChildIndex(index)).resolve(paths: paths, in: index)
        #expect(updated[protected] != nil)
        #expect(updated[deleted] == nil)
        #expect(updated[deleted + "/t1"] == nil)
    }

    @Test("A batch of 500 paths across 100,000 siblings")
    func wide() {
        let index = ThroughputTests.syntheticInventory(entries: 100_000)
        let map = ChildIndex(index)
        let numbers = (1...500).map { ($0 * 8_531) % 100_000 + 1 }
        let paths = numbers.map { index.path(of: $0) }
        let found = map.resolve(paths: paths + ["/synthetic", "/synthetic/nope"], in: index)
        #expect(found.count == 501)
        for (path, number) in zip(paths, numbers) {
            #expect(found[path] == Int32(number))
        }
        #expect(found["/synthetic"] == 0)
    }
}
