//
//  OffloadTests.swift
//  DiskBopKitTests
//
//  The feasibility gate the spec asks for, as tests: a copy between two
//  places with metadata preserved, the check, the Trash step, collision
//  naming, and what happens when the source changes or the copy is stopped.
//  Nothing here touches a real Trash — the Trash step is passed in.
//

import Foundation
import Testing
@testable import DiskBopCore
@testable import DiskBopKit

@Suite("Offload")
struct OffloadTests {

    private struct Bench {
        let root: URL
        let source: URL
        let destination: URL

        init() throws {
            root = URL(filePath: NSTemporaryDirectory())
                .appending(path: "diskbop-offload-\(UUID().uuidString)")
            source = root.appending(path: "source")
            destination = root.appending(path: "destination")
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(
                at: destination,
                withIntermediateDirectories: true
            )
        }

        func remove() { try? FileManager.default.removeItem(at: root) }

        @discardableResult
        func file(_ name: String, bytes: Int) throws -> URL {
            let url = source.appending(path: name)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            var data = Data(count: bytes)
            for index in stride(from: 0, to: bytes, by: 997) {
                data[index] = UInt8(index % 251)
            }
            try data.write(to: url)
            return url
        }

        func item(_ name: String, at url: URL) throws -> Offload.Item {
            var status = stat()
            #expect(lstat(url.path(percentEncoded: false), &status) == 0)
            return Offload.Item(
                path: url.path(percentEncoded: false),
                relativePath: name,
                bytes: Int64(status.st_size),
                fileID: UInt64(status.st_ino),
                modified: Inventory.referenceSeconds(fromUnix: Int64(status.st_mtimespec.tv_sec)),
                isDirectory: false
            )
        }
    }

    @Test("On one volume it is a rename: nothing copied, nothing trashed")
    func sameVolumeIsARename() throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try bench.file("a.mov", bytes: 4_000)
        let item = try bench.item("a.mov", at: url)
        var trashed: [URL] = []

        let outcome = Offload.move(item, into: bench.destination, trash: { trashed.append($0) })

        #expect(outcome == .renamed(to: bench.destination
            .appending(path: "a.mov").path(percentEncoded: false)))
        // Nothing went to the Trash, because nothing was copied: the file is
        // the same file, in a different place.
        #expect(trashed.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
    }

    @Test("A copy is byte for byte, and the original goes to the Trash after it")
    func verifiedCopy() throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try bench.file("Movies/clip.mov", bytes: 9_000_000)
        let item = try bench.item("Movies/clip.mov", at: url)
        var trashed: [URL] = []

        let outcome = Offload.move(
            item,
            into: bench.destination,
            sameVolume: { _, _ in false },
            trash: { trashed.append($0) }
        )

        let copied = bench.destination.appending(path: "Movies/clip.mov")
        #expect(outcome == .moved(to: copied.path(percentEncoded: false)))
        #expect(trashed == [url])
        // The bytes match, checked the same way the copier checks them.
        let before = try Offload.digest(of: url)
        let after = try Offload.digest(of: copied)
        #expect(before == after)
        // And nothing was left behind half-written.
        let left = try FileManager.default.contentsOfDirectory(
            atPath: copied.deletingLastPathComponent().path(percentEncoded: false)
        )
        #expect(!left.contains { $0.hasPrefix(".diskbop-") })
    }

    @Test("Dates and permissions travel with it")
    func metadata() throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try bench.file("a.mov", bytes: 4_000)
        let when = Date(timeIntervalSince1970: 1_500_000_000)
        try FileManager.default.setAttributes(
            [.modificationDate: when, .posixPermissions: 0o640],
            ofItemAtPath: url.path(percentEncoded: false)
        )
        let item = try bench.item("a.mov", at: url)

        _ = Offload.move(
            item,
            into: bench.destination,
            sameVolume: { _, _ in false },
            trash: { _ in }
        )

        let copied = bench.destination.appending(path: "a.mov")
        let attributes = try FileManager.default.attributesOfItem(
            atPath: copied.path(percentEncoded: false)
        )
        #expect(attributes[.modificationDate] as? Date == when)
        #expect(attributes[.posixPermissions] as? NSNumber == 0o640)
    }

    @Test("A name already taken is never overwritten")
    func collision() throws {
        let bench = try Bench()
        defer { bench.remove() }
        try Data("already here".utf8).write(to: bench.destination.appending(path: "a.mov"))
        let url = try bench.file("a.mov", bytes: 2_048)
        let item = try bench.item("a.mov", at: url)

        let outcome = Offload.move(
            item,
            into: bench.destination,
            sameVolume: { _, _ in false },
            trash: { _ in }
        )

        #expect(outcome == .moved(to: bench.destination
            .appending(path: "a (2).mov").path(percentEncoded: false)))
        let existing = try Data(contentsOf: bench.destination.appending(path: "a.mov"))
        #expect(existing == Data("already here".utf8))
    }

    @Test("A file that changed between the copy and the Trash is kept in place")
    func changedWhileCopying() throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try bench.file("a.mov", bytes: 2_048)
        var item = try bench.item("a.mov", at: url)
        // Pretend it was chosen when it had a different date: the identity
        // re-check has to notice.
        item = Offload.Item(
            path: item.path,
            relativePath: item.relativePath,
            bytes: item.bytes,
            fileID: item.fileID,
            modified: item.modified - 60,
            isDirectory: false
        )
        var trashed: [URL] = []

        let outcome = Offload.move(
            item,
            into: bench.destination,
            sameVolume: { _, _ in false },
            trash: { trashed.append($0) }
        )

        #expect(outcome == .failed(reason: "changed while copying, kept in place"))
        #expect(trashed.isEmpty)
        #expect(FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
        // The copy it had already made is gone.
        let left = try FileManager.default.contentsOfDirectory(
            atPath: bench.destination.path(percentEncoded: false)
        )
        #expect(left.isEmpty)
    }

    @Test("Stopping leaves the source alone and takes the part file with it")
    func stopping() throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try bench.file("a.mov", bytes: 8_000_000)
        let item = try bench.item("a.mov", at: url)
        var trashed: [URL] = []

        let outcome = Offload.move(
            item,
            into: bench.destination,
            isCancelled: { true },
            sameVolume: { _, _ in false },
            trash: { trashed.append($0) }
        )

        #expect(outcome == .failed(reason: "stopped"))
        #expect(trashed.isEmpty)
        #expect(FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
        let left = try FileManager.default.contentsOfDirectory(
            atPath: bench.destination.path(percentEncoded: false)
        )
        #expect(left.isEmpty)
    }

    @Test("Room is checked before the first byte is written")
    func roomFirst() throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try bench.file("a.mov", bytes: 1_024)
        let item = try bench.item("a.mov", at: url)

        // A destination inside the source is refused outright.
        let inside = Offload.Item(
            path: bench.source.path(percentEncoded: false),
            relativePath: "source",
            bytes: 1_024,
            fileID: item.fileID,
            modified: item.modified,
            isDirectory: true
        )
        #expect(throws: Offload.Failure.destinationInsideSource) {
            try Offload.check([inside], into: bench.source.appending(path: "deeper"))
        }

        // A believable size passes on a disk that has room.
        try Offload.check([item], into: bench.destination)

        // An impossible one does not.
        let huge = Offload.Item(
            path: item.path,
            relativePath: item.relativePath,
            bytes: 1 << 60,
            fileID: item.fileID,
            modified: item.modified,
            isDirectory: false
        )
        #expect(throws: (any Error).self) {
            try Offload.check([huge], into: bench.destination)
        }
    }
}

@MainActor
@Suite("After a copy is interrupted", .serialized)
struct OffloadJournalTests {

    private func folder() throws -> URL {
        let url = URL(filePath: NSTemporaryDirectory())
            .appending(path: "diskbop-journal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func journal(for destination: URL) throws -> OffloadJournal {
        ModelFixtures.useScratchHome()
        let values = try destination.resourceValues(forKeys: [.volumeUUIDStringKey])
        return OffloadJournal(disk: VolumeIdentity(uuid: try #require(values.volumeUUIDString)))
    }

    private func track(_ temporary: URL, in journal: OffloadJournal) throws {
        var info = stat()
        try #require(lstat(temporary.path, &info) == 0)
        journal.track(temporary, identity: info.st_ino)
    }

    @Test("An interrupted copy owns one exact scratch file")
    func sweepsPartFiles() throws {
        let destination = try folder()
        defer { try? FileManager.default.removeItem(at: destination) }
        let journal = try journal(for: destination)
        defer { journal.finish() }
        let movies = destination.appending(path: "Movies")
        try FileManager.default.createDirectory(at: movies, withIntermediateDirectories: true)
        let part = OffloadJournal.temporary(in: movies)
        try Data(count: 1_024).write(to: part)
        try track(part, in: journal)
        let other = OffloadJournal.temporary(in: movies)
        let old = movies.appending(path: ".diskbop-clip.mov.part")
        let finished = movies.appending(path: "clip.mov")
        for file in [other, old, finished] { try Data(count: 2_048).write(to: file) }

        OffloadJournal.sweepIfNeeded(for: journal.disk)
        #expect(!FileManager.default.fileExists(atPath: part.path))
        for file in [other, old, finished] { #expect(try Data(contentsOf: file).count == 2_048) }
        let note = try #require(AppSupport.operationFile(for: journal.disk.rawValue))
        #expect(!FileManager.default.fileExists(atPath: note.path))
    }

    @Test("Reconnect keeps a replacement file at the temporary path")
    func sweepsOnReconnect() throws {
        let destination = try folder()
        defer { try? FileManager.default.removeItem(at: destination) }
        let journal = try journal(for: destination)
        defer { journal.finish() }
        let part = OffloadJournal.temporary(in: destination)
        try Data(count: 512).write(to: part)
        try track(part, in: journal)
        let record = try #require(AppSupport.operationFile(for: journal.disk.rawValue))
        #expect(FileManager.default.fileExists(atPath: record.path))
        try Data(count: 101).write(to: part, options: .atomic)
        OffloadJournal.sweepIfNeeded(for: journal.disk)
        #expect(try Data(contentsOf: part).count == 101)
        #expect(!FileManager.default.fileExists(atPath: record.path))
    }

    /// The common case, and the one that has to cost nothing: a disk connects,
    /// there is no note about it, and nothing is walked or written.
    @Test("A disk that never had a copy interrupted has nothing to sweep")
    func nothingToDo() throws {
        let identity = VolumeIdentity(uuid: "journal-never")
        OffloadJournal.sweepIfNeeded(for: identity)

        let note = try #require(AppSupport.operationFile(for: identity.rawValue))
        #expect(!FileManager.default.fileExists(atPath: note.path(percentEncoded: false)))
    }

    /// Stop has to stop the file being copied, not the one after it.
    ///
    /// `Offload.move` has always known how to abandon a copy mid-file, remove
    /// the part file and leave the original alone. The app passed it
    /// `isCancelled: { false }`, so pressing Stop during a forty-gigabyte
    /// video did nothing until that video had finished copying.
    @Test("stopping mid-file leaves the original and removes the half-copy")
    func stoppingMidCopyLeavesNothingBehind() throws {
        let source = try folder()
        let destination = try folder()
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: destination)
        }

        let file = source.appending(path: "big.mov")
        try Data(count: 4 * 1_024 * 1_024).write(to: file)
        var status = stat()
        #expect(lstat(file.path(percentEncoded: false), &status) == 0)
        let item = Offload.Item(
            path: file.path(percentEncoded: false),
            relativePath: "big.mov",
            bytes: Int64(status.st_size),
            fileID: UInt64(status.st_ino),
            modified: Inventory.referenceSeconds(fromUnix: Int64(status.st_mtimespec.tv_sec)),
            isDirectory: false
        )

        // Stopped after the first chunk, which is what pressing the button
        // part-way through looks like from in here.
        // Cancelled from inside the progress callback, which is what pressing
        // the button part-way through looks like from in here. The token is
        // the shared thing on purpose: the copy runs off the main actor.
        let token = ScanToken()
        let trashed = TrashedPaths()
        let result = Offload.move(
            item,
            into: destination,
            isCancelled: { token.isCancelled },
            onProgress: { _ in token.cancel() },
            sameVolume: { _, _ in false },
            trash: { trashed.add($0) }
        )

        guard case .failed(let reason) = result else {
            Issue.record("a stopped copy is not a completed one: \(result)")
            return
        }
        #expect(reason == "stopped")

        // The original is untouched and nothing of the copy is left.
        #expect(trashed.isEmpty)
        #expect(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
        let left = try FileManager.default.contentsOfDirectory(
            at: destination, includingPropertiesForKeys: nil, options: []
        )
        #expect(left.isEmpty, "left behind: \(left.map(\.lastPathComponent))")
    }
}

@MainActor
@Suite("Stopping an offload")
struct OffloadStopTests {

    /// The test above proves `Offload.move` honours cancellation, which it
    /// always did. The bug was the wiring: the app handed it
    /// `isCancelled: { false }`, so nothing it knew how to do ever happened.
    /// This is the join — the button reaches the thing the copy is reading.
    @Test("Stop reaches the copy, not just the loop around it")
    func stopCancelsTheTokenTheCopyReads() {
        let model = AppModel(settings: .temporary())
        #expect(model.offloadToken == nil)

        // What `runOffload` puts there before the first file.
        let token = ScanToken()
        model.offloadToken = token
        #expect(!token.isCancelled)

        model.stopOffload()
        #expect(token.isCancelled)
    }
}

/// Somewhere for the fake Trash to record what it was handed, from whichever
/// thread the copy happened to be on.
private final class TrashedPaths: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [URL] = []

    var isEmpty: Bool {
        lock.lock()
        defer { lock.unlock() }
        return paths.isEmpty
    }

    func add(_ url: URL) {
        lock.lock()
        paths.append(url)
        lock.unlock()
    }
}
