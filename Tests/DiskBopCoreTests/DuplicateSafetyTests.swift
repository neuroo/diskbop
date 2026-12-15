//
//  DuplicateSafetyTests.swift
//  DiskBopCoreTests
//

import Foundation
import Testing
@testable import DiskBopCore
import DiskBopFixtures

@Suite("Duplicate reads and replacements")
struct DuplicateSafetyTests {
    private func candidates(_ count: Int, bytes: Int) -> [Duplicates.Candidate] {
        (1...count).map {
            Duplicates.Candidate(
                node: Int32($0), path: "/fake/\($0)", bytes: Int64(bytes), storageID: UInt64($0)
            )
        }
    }

    @Test("Equal short reads cannot prove equal files")
    func shortRead() {
        let report = DuplicateScan.run(candidates(2, bytes: 100), read: { _, _, size in
            Data(count: Int(size) - 1)
        })
        #expect(report.groups.isEmpty)
        #expect(report.unreadable == 2)
        #expect(report.filesRead == 0)
    }

    @Test("Small files are hashed once with progress throttled")
    func onePass() {
        var ticks = [DuplicateScan.Progress]()
        var calls = 0
        let input = candidates(100, bytes: 64)
        let report = DuplicateScan.run(input, onProgress: { ticks.append($0) }, read: { _, _, size in
            calls += 1
            return Data(count: Int(size))
        })
        #expect(report.groups.first?.count == 100)
        #expect(report.filesRead == 100 && report.bytesRead == 6_400)
        #expect(calls == 100)
        #expect(ticks.count < calls)
        #expect(ticks.first?.done == 0 && ticks.last?.done == 99)
        #expect(ticks.allSatisfy { $0.stage == .sampling })
    }

    @Test("Cancel a full read after the first chunk")
    func stopBetweenChunks() {
        var reads = 0
        let size = Duplicates.chunkBytes * 3
        let input = candidates(2, bytes: size)
        let report = DuplicateScan.run(input, isCancelled: { reads >= 5 }, read: { _, _, bytes in
            reads += 1
            return Data(count: Int(bytes))
        })
        #expect(report.wasStopped)
        #expect(reads == 5)
        #expect(report.groups.isEmpty && report.filesRead == 0)
        #expect(report.bytesRead == Int64(Duplicates.chunkBytes + 4 * Duplicates.sampleBytes))
    }

    @Test("Same content at a new inode needs another scan")
    func replaced() throws {
        let tree = try FixtureTree(name: "duplicate-changed")
        defer { tree.remove() }
        let bytes = Data(repeating: 3, count: 10_000)
        for name in ["first", "second"] {
            try bytes.write(to: tree.root.appending(path: name))
        }
        let index = try DirectoryScanner.scan(root: tree.root).get().inventory
        let files = Duplicates.candidates(in: index, children: ChildIndex(index))
        #expect(files.count == 2)
        try bytes.write(to: tree.root.appending(path: "second"), options: .atomic)
        let report = DuplicateScan.run(files)
        #expect(report.groups.isEmpty && report.unreadable == 1)
    }

    @Test("Estimate accounts for hidden ancestors and unique sizes")
    func estimate() throws {
        var tree = try FixtureTree(name: "duplicate-estimate")
        defer { tree.remove() }
        for path in ["a", "b", ".archive/c"] { try tree.file(path, bytes: 5_000) }
        try tree.file("other", bytes: 6_000)
        let index = try DirectoryScanner.scan(root: tree.root).get().inventory
        let map = ChildIndex(index)
        for hidden in [false, true] {
            let estimate = Duplicates.estimate(in: index, children: map, includeHidden: hidden)
            let files = Duplicates.candidates(in: index, children: map, includeHidden: hidden)
            #expect(estimate.files == (hidden ? 3 : 2))
            #expect(estimate.files == files.count)
            #expect(estimate.bytes == files.reduce(0) { $0 + $1.bytes })
        }
    }
}
