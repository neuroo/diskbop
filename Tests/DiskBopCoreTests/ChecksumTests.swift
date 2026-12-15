//
//  ChecksumTests.swift
//  DiskBopCoreTests
//
//  The streaming sum has one job: be the same number as the one-shot sum. If
//  it is not, every index already on disk fails its check and is silently
//  rescanned.
//

import Foundation
import DiskBopFixtures
import Testing
@testable import DiskBopCore

@Suite("The snapshot checksum")
struct ChecksumTests {

    private func bytes(_ count: Int, seed: UInt64) -> [UInt8] {
        var state = seed
        return (0..<count).map { _ in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return UInt8(truncatingIfNeeded: state >> 33)
        }
    }

    /// Split at every offset, including the ones that cut a word in half —
    /// which is the only case a streaming sum can get wrong, and the case
    /// column boundaries produce constantly.
    @Test("streamed in pieces, it is the same number")
    func piecesAgreeWithTheWhole() {
        for length in [0, 1, 7, 8, 9, 15, 16, 17, 64, 1_000, 4_097] {
            let payload = bytes(length, seed: UInt64(length) &+ 7)
            let whole = payload.withUnsafeBytes(Checksum.of)

            for split in 0...length {
                var running = Checksum.Running()
                payload[0..<split].withUnsafeBytes { running.update($0) }
                payload[split...].withUnsafeBytes { running.update($0) }
                #expect(running.finish() == whole, "\(length) bytes split at \(split)")
            }
        }
    }

    @Test("and in many pieces of awkward sizes")
    func manyPieces() {
        let payload = bytes(10_000, seed: 99)
        let whole = payload.withUnsafeBytes(Checksum.of)
        for piece in [1, 2, 3, 5, 7, 11, 13, 8, 9, 1_024] {
            var running = Checksum.Running()
            var offset = 0
            while offset < payload.count {
                let end = min(offset + piece, payload.count)
                payload[offset..<end].withUnsafeBytes { running.update($0) }
                offset = end
            }
            #expect(running.finish() == whole, "pieces of \(piece)")
        }
    }
}

@Suite("Writing an index to a file")
struct SnapshotWritingTests {

    /// The streamed file has to be the same file. If it is not, either every
    /// index on disk becomes unreadable or — worse — a file written one way
    /// and read the other comes back subtly wrong.
    @Test("the streamed file is byte for byte the built one")
    func streamedMatchesEncoded() throws {
        var fixture = try FixtureTree(name: "snapshot-stream")
        defer { fixture.remove() }
        try fixture.file("a/one.bin", bytes: 4_096)
        try fixture.file("a/b/two.bin", bytes: 8_192)
        try fixture.file("réson ance.txt", bytes: 17)
        let inventory = try Scan.run(root: fixture.root).get().inventory

        let file = FileManager.default.temporaryDirectory
            .appending(path: "diskbop-stream-\(UUID().uuidString).idx")
        defer { try? FileManager.default.removeItem(at: file) }
        try InventorySnapshot.write(inventory, to: file)

        #expect(try Data(contentsOf: file) == InventorySnapshot.encoded(inventory))
        let read = try InventorySnapshot.read(from: file)
        #expect(read.count == inventory.count)
        #expect(read.totalAllocated == inventory.totalAllocated)
    }

    @Test("an empty index round-trips too")
    func emptyRoundTrips() throws {
        let inventory = Inventory.empty(root: URL(filePath: "/nowhere"))
        let file = FileManager.default.temporaryDirectory
            .appending(path: "diskbop-empty-\(UUID().uuidString).idx")
        defer { try? FileManager.default.removeItem(at: file) }
        try InventorySnapshot.write(inventory, to: file)
        #expect(try Data(contentsOf: file) == InventorySnapshot.encoded(inventory))
    }

    /// Written beside the target and renamed, so nothing ever opens a file
    /// that is half an index.
    @Test("nothing is left behind beside the file")
    func noLeftovers() throws {
        var fixture = try FixtureTree(name: "snapshot-leftovers")
        defer { fixture.remove() }
        try fixture.file("one.bin", bytes: 4_096)
        let inventory = try Scan.run(root: fixture.root).get().inventory

        let folder = FileManager.default.temporaryDirectory
            .appending(path: "diskbop-leftovers-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "disk.idx")
        try InventorySnapshot.write(inventory, to: file)
        try InventorySnapshot.write(inventory, to: file)

        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
        #expect(left == ["disk.idx"], "left \(left)")
    }
}
