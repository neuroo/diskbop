//
//  StartupTests.swift
//  DiskBopKitTests
//
//  What somebody waits for after a double-click. The scanner's numbers are
//  about a disk being read; these are about the app being usable, which is a
//  different question and had never been measured.
//
//      DISKBOP_BENCHMARK=1 swift test -c release --filter StartupTests
//

import Foundation
import Testing
@testable import DiskBopCore
@testable import DiskBopKit

@MainActor
@Suite("What launch costs")
struct StartupTests {

    nonisolated static let isEnabled = ProcessInfo.processInfo.environment["DISKBOP_BENCHMARK"] != nil

    private func milliseconds(_ work: () -> Void) -> Double {
        let started = DispatchTime.now()
        work()
        return Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1e6
    }

    private func milliseconds(_ work: () async -> Void) async -> Double {
        let started = DispatchTime.now()
        await work()
        return Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1e6
    }

    /// One measurement, in a column, so a run reads as a list of what somebody
    /// is waiting for rather than as a wall of format strings.
    private func report(_ label: String, _ elapsed: Double, _ note: String = "") {
        print(String(format: "  %-30@ %7.1f ms  %@", label as NSString, elapsed, note as NSString))
    }

    /// A million entries in the shape of a real tree, built here because the
    /// scanner's own fixtures live in the other test target.
    static func tree(entries: Int, root: URL = URL(filePath: "/startup"), deviceID: Int32 = 1) -> Inventory {
        let storage = InventoryStorage()
        storage.reserve(entries + 1)
        storage.appendRoot(name: "Startup")
        var identifier: UInt64 = 1
        let now = Int32(Date().timeIntervalSinceReferenceDate)

        func batch(under node: Int32, names: [String], directories: Bool) -> [Int32] {
            var batch = DirectoryBatch(
                node: node,
                insidePackage: false,
                handle: nil,
                nameBytes: [],
                entries: [],
                errorCode: 0
            )
            for name in names {
                let offset = UInt32(batch.nameBytes.count)
                batch.nameBytes.append(contentsOf: name.utf8)
                identifier += 1
                batch.entries.append(ScannedEntry(
                    nameOffset: offset,
                    nameLength: UInt16(name.utf8.count),
                    flags: directories ? Inventory.Flags.directory.rawValue : 0,
                    kind: FileKindTable.kind(forName: name).rawValue,
                    fileID: identifier,
                    logicalSize: directories ? 0 : Int64(identifier % 9_973) * 4_096,
                    allocatedSize: directories ? 0 : Int64(identifier % 9_973) * 4_096,
                    modified: now - Int32(identifier % 94_608_000)
                ))
            }
            return storage.append(batch)
        }

        let top = batch(under: 0, names: (0..<40).map { "dir-\($0)" }, directories: true)
        var leaves: [Int32] = []
        for (index, folder) in top.enumerated() {
            leaves.append(contentsOf: batch(
                under: folder,
                names: (0..<40).map { "dir-\(index)-\($0)" },
                directories: true
            ))
        }
        let perLeaf = max(1, (entries - leaves.count - top.count) / max(leaves.count, 1))
        for leaf in leaves {
            _ = batch(
                under: leaf,
                names: (0..<perLeaf).map { "file-\(identifier &+ UInt64($0)).dat" },
                directories: false
            )
        }
        return storage.finish(root: root, deviceID: deviceID)
    }

    /// A week of changes on a busy disk. The ring holds up to two million
    /// records and a developer's home folder fills a large part of it.
    private func changeLog(_ count: Int) -> ChangeLog {
        var log = ChangeLog()
        let now = Date()
        log.append(contentsOf: (0..<count).map { index in
            FileChange(
                noticedAt: now.addingTimeInterval(-Double(index % 600_000)),
                previousCheck: now,
                operation: index.isMultiple(of: 7) ? .removed : .changed,
                fileID: UInt64(index),
                parentFileID: 1,
                name: "file-\(index).swift",
                path: "/Users/somebody/work/project/Sources/Module/file-\(index).swift",
                allocatedSize: 4_096,
                modified: 0
            )
        })
        return log
    }

    @Test("reading a week of changes back", .enabled(if: Self.isEnabled))
    func changeLogLoad() throws {
        for count in [50_000, 200_000, 1_000_000] {
            let log = changeLog(count)
            var bytes = Data()
            let write = milliseconds { bytes = log.encoded() }
            var read = ChangeLog()
            let load = milliseconds { read = ChangeLog(decoding: bytes) }
            #expect(read.records.count == count)

            // What one refresh costs now: the thousand changes a burst
            // produces, put on the end, against writing all of the above out
            // again — which is what it used to do every few seconds.
            let burst = Array(log.records.prefix(1_000))
            let appended = milliseconds { _ = ChangeLog.encoded(burst) }

            let megabytes = String(format: "%.1f MB", Double(bytes.count) / 1_048_576)
            report("\(count.formatted()) changes, written", write, megabytes)
            report("read back", load)
            report("one refresh appends", appended, "instead of writing all of it again")
        }
    }

    @Test("restoring the saved index before reading a week of changes",
          .enabled(if: Self.isEnabled))
    func launchSequence() async throws {
        // One disk with a real index, a week of changes and a month of
        // capacity readings — the state a watched disk is in every morning.
        let inventory = Self.tree(entries: 1_000_000)
        ModelFixtures.useScratchHome()
        let disk = ModelFixtures.mountedDisk(at: inventory.root, name: "startup-\(UUID())")
        let identity = disk.identity
        let model = AppModel(settings: .temporary())
        model.settings.keepsHistory = true
        ModelFixtures.showing(disk, in: model)
        defer { model.stop() }

        let indexFile = try #require(AppSupport.indexFile(for: identity.rawValue))
        let wrote = milliseconds { try? InventorySnapshot.write(inventory, to: indexFile) }
        defer { try? FileManager.default.removeItem(at: indexFile) }

        var capacity = CapacityLog()
        for hour in (0..<(30 * 24)).reversed() {
            _ = capacity.append(CapacityPoint(
                readAt: Date().addingTimeInterval(-Double(hour) * 3_600),
                available: 100_000_000_000,
                total: 500_000_000_000
            ))
        }
        #expect(capacity.points.count == 720)
        HistoryStore.save(capacity, for: identity)
        HistoryStore.save(changeLog(200_000), for: identity)
        defer { HistoryStore.forget(identity) }

        // Split, because the whole was sixty-five times what the snapshot
        // benchmark reports for the same work and the difference has to be
        // somewhere specific. It was the first touch of a file just written:
        // cold pages, not decoding.
        var bytes = Data()
        let readFile = milliseconds {
            bytes = (try? Data(contentsOf: indexFile, options: .mappedIfSafe)) ?? Data()
        }
        let decode = milliseconds { _ = try? InventorySnapshot.decoded(bytes) }
        let loadIndex = await milliseconds { _ = await ScanService.loadIndex(from: indexFile) }
        let startup = await milliseconds {
            async let indexes: Void = model.restoreIndexes()
            await model.restoreHistory()
            await indexes
        }
        #expect(disk.inventory?.count == inventory.count)
        #expect(disk.childIndex != nil)
        #expect(disk.capacityLog.points.count == 720)
        #expect(!model.results.nodes.isEmpty)
        #expect(!disk.hasLoadedChanges)
        let loadChanges = await milliseconds { await model.loadChangesIfNeeded(on: disk) }
        #expect(disk.changeLog.records.count == 200_000)

        print("\n  a million-entry index")
        let megabytes = String(format: "%.1f MB", Double(bytes.count) / 1_048_576)
        report("mapping the file", readFile, megabytes)
        report("decoding it", decode)
        report("written", wrote)
        report("read back", loadIndex)
        report("restored and browsable", startup, "index + map + directory snapshot + 720 readings")
        report("a week of changes", loadChanges, "on demand, off the main actor")
    }
}

@MainActor
@Suite("Keeping a week of changes")
struct ChangeLogWritingTests {

    private func changes(_ count: Int, from: Int = 0, now: Date = Date()) -> [FileChange] {
        (from..<(from + count)).map { index in
            FileChange(
                noticedAt: now,
                previousCheck: now,
                operation: .changed,
                fileID: UInt64(index),
                parentFileID: 1,
                name: "file-\(index).swift",
                path: "/Users/somebody/work/file-\(index).swift",
                allocatedSize: 4_096,
                modified: 0
            )
        }
    }

    /// The file must grow by what happened, not be written out again. A busy
    /// disk produces changes every few seconds, and rewriting a 25 MB log each
    /// time is the same mistake as rewriting the index.
    @Test("A refresh appends what it saw, and rewrites nothing")
    func appendsRatherThanRewrites() throws {
        let identity = VolumeIdentity(uuid: "append-test")
        defer { HistoryStore.forget(identity) }

        var log = ChangeLog()
        let first = changes(2_000)
        let trimmed = log.append(contentsOf: first)
        HistoryStore.append(first, to: log, trimmed: trimmed, for: identity)

        let url = try #require(HistoryStore.changeLogFile(for: identity))
        // Asked of the filesystem each time: a URL caches its resource values,
        // and a cached size would make this test agree with any answer.
        func size() throws -> Int {
            let attributes = try FileManager.default.attributesOfItem(
                atPath: url.path(percentEncoded: false)
            )
            return (attributes[.size] as? Int) ?? 0
        }
        let afterFirst = try size()

        // A second refresh, a tenth the size of the first.
        let second = changes(200, from: 2_000)
        let alsoTrimmed = log.append(contentsOf: second)
        HistoryStore.append(second, to: log, trimmed: alsoTrimmed, for: identity)
        let afterSecond = try size()

        // It grew by roughly a tenth, rather than being written again.
        let growth = afterSecond - afterFirst
        #expect(growth > 0)
        #expect(growth < afterFirst / 5, "grew by \(growth) against a file of \(afterFirst)")

        // And every record is there, read back from a file nobody rewrote.
        let read = HistoryStore.loadChangeLog(for: identity)
        #expect(read.records.count == 2_200)
        #expect(read.records.last?.name == "file-2199.swift")
    }

    /// Appending is only right while the head of the log is still there. Once
    /// retention has dropped records the file has to be written out again, or
    /// the new ones are piled on top of the very records that just expired.
    @Test("A log that lost its head is written out whole")
    func trimmingRewrites() throws {
        let identity = VolumeIdentity(uuid: "trim-test")
        defer { HistoryStore.forget(identity) }

        // Eight days old, and written down while they were still inside
        // retention — `now` is the clock this log is keeping, so the records
        // survive their own append and expire on the next one.
        let eightDaysAgo = Date().addingTimeInterval(-8 * 86_400)
        var log = ChangeLog()
        let old = changes(500, now: eightDaysAgo)
        _ = log.append(contentsOf: old, now: eightDaysAgo)
        HistoryStore.append(old, to: log, trimmed: false, for: identity)
        #expect(HistoryStore.loadChangeLog(for: identity).records.count == 500)

        let fresh = changes(10, from: 500)
        let trimmed = log.append(contentsOf: fresh)
        #expect(trimmed, "a record from eight days ago is past a seven-day retention")
        HistoryStore.append(fresh, to: log, trimmed: trimmed, for: identity)

        // Ten, not five hundred and ten: the expired records went with the
        // rewrite rather than staying in the file underneath the new ones.
        let read = HistoryStore.loadChangeLog(for: identity)
        #expect(read.records.count == 10)
        #expect(read.records.allSatisfy { $0.name.hasPrefix("file-5") })
    }

    @Test("A missing file is written from scratch, not appended to")
    func firstWriteMakesTheFile() throws {
        let identity = VolumeIdentity(uuid: "first-write")
        defer { HistoryStore.forget(identity) }

        let first = changes(5)
        var log = ChangeLog()
        _ = log.append(contentsOf: first)
        HistoryStore.append(first, to: log, trimmed: false, for: identity)

        #expect(HistoryStore.loadChangeLog(for: identity).records.count == 5)
    }
}
