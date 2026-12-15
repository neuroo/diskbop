//
//  ThroughputTests.swift
//  DiskBopCoreTests
//
//  Measures the two engines against each other on the same tree. A benchmark,
//  not a test: it reports numbers rather than asserting them, so it stays out
//  of the way of an ordinary run.
//
//      DISKBOP_BENCHMARK=1 swift test -c release --filter Throughput
//
//  Point it at real media, which is the only measurement that means anything
//  for a disk that is not this one:
//
//      DISKBOP_BENCHMARK=1 DISKBOP_BENCH_PATH=/Volumes/Studio \
//          swift test -c release --filter Throughput
//
//  The regression tripwires that do assert live in ScannerTests.
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore

@Suite("Throughput", .serialized)
struct ThroughputTests {

    static let isEnabled = ProcessInfo.processInfo.environment["DISKBOP_BENCHMARK"] != nil
    static let externalPath = ProcessInfo.processInfo.environment["DISKBOP_BENCH_PATH"]

    /// Large enough that per-directory overhead stops dominating, small enough
    /// to build in a few seconds.
    static let directories = 500
    static let filesPerDirectory = 200

    /// Best of several runs, because noise on a shared machine only ever
    /// makes a run slower. A mean would report the machine; the best run
    /// reports the code, and is what another machine can reproduce.
    static let rounds = 3

    private func best(_ runs: [ScanStatistics]) -> ScanStatistics {
        runs.min { $0.duration < $1.duration } ?? ScanStatistics()
    }

    private func report(_ statistics: ScanStatistics, label: String) {
        let rate = statistics.throughput / 1000
        print(String(
            format: "  %-22@ %8.3f s  %9.1fk entries/s  %7d dirs  %6d syscalls",
            label as NSString,
            statistics.duration,
            rate,
            statistics.directories,
            statistics.bulkCalls
        ))
    }

    @Test("engines and worker counts, on one tree", .enabled(if: isEnabled))
    func compareEngines() throws {
        let root: URL
        var fixture: FixtureTree?
        if let externalPath = Self.externalPath {
            root = URL(filePath: externalPath)
        } else {
            var built = try FixtureTree(name: "bench")
            print("building \(Self.directories * Self.filesPerDirectory) files…")
            try built.grow(
                directories: Self.directories,
                filesPerDirectory: Self.filesPerDirectory,
                bytes: 512
            )
            fixture = built
            root = built.root
        }
        defer { fixture?.remove() }

        print("\nScanning \(root.path(percentEncoded: false))")

        // Warm the metadata cache first, so the comparison is between the
        // engines rather than between one cold run and three warm ones. A cold
        // disk is a separate measurement: see Scripts/benchmark.sh.
        _ = try DirectoryScanner.scan(root: root, options: ScanOptions(workerCount: 1)).get()

        for workers in [1, 2, 4, 8] {
            var runs: [ScanStatistics] = []
            for _ in 0..<Self.rounds {
                let result = try DirectoryScanner.scan(
                    root: root, options: ScanOptions(workerCount: workers)
                ).get()
                #expect(!result.inventory.isEmpty)
                runs.append(result.statistics)
            }
            report(best(runs), label: "bulk, \(workers) worker\(workers == 1 ? "" : "s")")
        }

        var reference: [ScanStatistics] = []
        for _ in 0..<Self.rounds {
            reference.append(try FoundationDirectoryScanner.scan(root: root).get().statistics)
        }
        report(best(reference), label: "foundation")
        print("  entries: \(best(reference).entries.formatted())")
    }

    @Test("memory held per entry", .enabled(if: isEnabled))
    func memoryPerEntry() throws {
        var fixture = try FixtureTree(name: "footprint")
        defer { fixture.remove() }
        try fixture.grow(directories: 400, filesPerDirectory: 250, bytes: 16)

        let before = Self.residentBytes()
        let result = try DirectoryScanner.scan(root: fixture.root).get()
        let after = Self.residentBytes()
        let entries = max(result.inventory.count, 1)
        let index = result.inventory.memoryFootprint
        print(String(
            format: "\n  %d entries: %.1f MB index (%.1f bytes/entry), %.1f MB resident growth",
            entries,
            Double(index) / 1_048_576,
            Double(index) / Double(entries),
            Double(after - before) / 1_048_576
        ))
    }

    @Test("filtering a million entries", .enabled(if: isEnabled))
    func filterMillionEntries() async {
        let inventory = Self.syntheticInventory(entries: 1_000_000)
        print(String(
            format: "\n  1,000,000 entries, %.1f MB index",
            Double(inventory.memoryFootprint) / 1_048_576
        ))

        var queries: [(String, FileQuery)] = []
        queries.append(("no filter, largest first", FileQuery()))
        var older = FileQuery()
        older.age = .olderThan(months: 12)
        older.minimumBytes = 100 * 1_048_576
        queries.append(("older than 1 year, >= 100 MB", older))
        var kinds = older
        kinds.kinds = [.video, .archive]
        queries.append(("+ videos and archives", kinds))
        var oldest = FileQuery()
        oldest.sort = .oldestFirst
        queries.append(("oldest first", oldest))
        var search = FileQuery()
        search.searchText = "file-4242"
        queries.append(("search", search))

        // Compare serial and interactive searches on exactly the same inventory.
        let biggest = Self.syntheticInventory(entries: 5_000_000)
        var typed = FileQuery()
        typed.searchText = "file-4242"
        _ = InventoryQuery.run(typed, on: biggest)
        let keystroke = InventoryQuery.run(typed, on: biggest)
        report("search five million entries, serial", keystroke.duration * 1000)
        _ = await InventoryQuery.search(typed, on: biggest)
        var times: [Double] = []
        for _ in 0..<7 {
            let interactive = await InventoryQuery.search(typed, on: biggest)
            #expect(interactive.nodes == keystroke.nodes)
            #expect(interactive.matchCount == keystroke.matchCount)
            times.append(interactive.duration * 1000)
        }
        report("search five million entries, median of 7", times.sorted()[3], budget: 16)
        report("search five million entries, slowest of 7", times.max() ?? 0, budget: 16)

        for (label, query) in queries {
            // Twice: the first run pays for whatever the allocator does once.
            _ = InventoryQuery.run(query, on: inventory)
            let results = InventoryQuery.run(query, on: inventory)
            let matches = "\(results.matchCount.formatted()) matches"
            report(label, results.duration * 1000, note: matches)
        }
    }

    /// The history screens, on a million entries.
    ///
    /// Every figure here is a budget in the v4 spec, and they are measured
    /// together because they run together: a timeline step is a snapshot load,
    /// a diff and a list, and the one that is slow is the one worth knowing.
    @Test("the history screens", .enabled(if: isEnabled))
    func historyScreens() throws {
        reportMachine()
        let inventory = Self.syntheticTree(entries: 1_000_000)
        print(String(format: "\n  %@ entries", inventory.count.formatted() as NSString))
        let today = DirectorySnapshot(of: inventory, takenAt: Date())
        print(String(format: "\n  %d folders in a snapshot", today.folders.count))

        _ = today.encoded()
        var bytes = Data()
        measure("write a snapshot", budget: 50) { bytes = today.encoded() }
        let readBack = milliseconds { _ = DirectorySnapshot(decoding: bytes) }
        let megabytes = String(format: "%.1f MB", Double(bytes.count) / 1_048_576)
        report("read one back", readBack, note: megabytes)

        // Twenty-three days, which is what the timeline shows at most.
        let days = (0..<23).map { day in
            DirectorySnapshot(
                takenAt: Date().addingTimeInterval(-Double(day) * 86_400),
                rootPath: today.rootPath,
                isPartial: false,
                folders: today.folders
            )
        }
        let encoded = days.map { $0.encoded() }
        measure("load 23 snapshots", budget: 100) {
            for data in encoded { _ = DirectorySnapshot(decoding: data) }
        }

        _ = InventoryDiff(from: days[1], to: days[0])
        measure("one timeline step", budget: 16) {
            _ = InventoryDiff(from: days[1], to: days[0])
        }
        historyPasses(inventory, childIndex: ChildIndex(inventory))
        try historyLogs()
    }

    /// The passes over the index: strata, twins, allowances.
    private func historyPasses(_ inventory: Inventory, childIndex: ChildIndex) {
        // With the child index the screen already has, which is how the app
        // calls it. Without one it has to build it first, and that — not the
        // pass — is what the figure below it measures.
        measure("the strata pass", budget: 5) { _ = Strata.of(inventory, children: childIndex) }

        let allowances = Dictionary(uniqueKeysWithValues: (0..<20).map {
            (inventory.rootPath + "/dir-\($0)/dir-\($0)-0", Int64(1_000_000))
        })
        measure("twenty allowances") {
            _ = Allowances.readings(for: allowances, in: inventory, children: childIndex)
        }
        measure("build a twins table", budget: 20) {
            _ = Twins.Table(of: inventory, disk: VolumeIdentity(uuid: "bench"), diskName: "Bench")
        }
        // Split three ways, because they have nothing in common: one walks a
        // million names, one allocates a table big enough for what it found,
        // and one scatters a million entries across it.
        var prints: [UInt64] = []
        measure("  the fingerprints") { prints = Twins.fingerprints(of: inventory) }
        let live = Twins.fingerprintableCount(in: inventory)
        var table = FingerprintTable(sizedFor: live)
        measure("  sizing the table") { table = FingerprintTable(sizedFor: live) }
        measure("  filling it") { _ = table.fill(from: prints) }

        let twinTable = Twins.Table(
            of: inventory,
            disk: VolumeIdentity(uuid: "bench"),
            diskName: "B"
        )
        let index = Twins.Index(tables: [twinTable])
        measure("one twin lookup", budget: 1) {
            _ = index.hasTwin(42, in: inventory, on: VolumeIdentity(uuid: "other"))
        }
    }

    /// The Drawer's search: five saved indexes, cold and warm.
    ///
    /// Cold means what it says — the five indexes are written out and read
    /// back, which is what the Drawer does with a disk that is not plugged in.
    /// Searching five inventories that had never left memory measured the warm
    /// case twice and called one of them cold.
    private func drawerSearch() throws {
        let folder = URL(filePath: NSTemporaryDirectory())
            .appending(path: "diskbop-drawer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let files = try (0..<5).map { disk -> URL in
            let file = folder.appending(path: "disk-\(disk).idx")
            try InventorySnapshot.write(Self.syntheticTree(entries: 200_000), to: file)
            return file
        }
        var query = FileQuery()
        query.searchText = "file-4242"

        var loaded: [Inventory] = []
        measure("search five disks, cold", budget: 100) {
            loaded = files.compactMap { try? InventorySnapshot.read(from: $0) }
            for inventory in loaded { _ = InventoryQuery.run(query, on: inventory, limit: 40) }
        }
        measure("and warm", budget: 10) {
            for inventory in loaded { _ = InventoryQuery.run(query, on: inventory, limit: 40) }
        }
    }

    /// The two logs the Changes tab reads, and the forecast.
    private func historyLogs() throws {
        var log = ChangeLog()
        log.append(contentsOf: (0..<50_000).map { index in
            FileChange(
                noticedAt: Date().addingTimeInterval(-Double(index % 604_800)),
                previousCheck: Date(),
                operation: index.isMultiple(of: 3) ? .removed : .changed,
                fileID: UInt64(index),
                parentFileID: 0,
                name: "file-\(index)",
                path: "/bench/file-\(index)",
                allocatedSize: 4096,
                modified: 0
            )
        })
        measure("seven days of gone", budget: 10) { _ = log.disappeared() }

        var capacity = CapacityLog()
        for hour in 0..<(30 * 24) {
            _ = capacity.append(CapacityPoint(
                readAt: Date().addingTimeInterval(-Double(hour) * 3600),
                available: 100_000_000_000 + Int64(hour) * 1_000_000,
                total: 500_000_000_000
            ))
        }
        measure("the weather", budget: 1) {
            _ = Weather.forecast(from: capacity, now: Date(), isLow: false)
        }
        try drawerSearch()
    }

    /// Times one block, in milliseconds.
    func milliseconds(_ work: () -> Void) -> Double {
        let started = DispatchTime.now()
        work()
        return Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1e6
    }

    /// Times one block and prints it against the budget the spec set for it.
    @discardableResult
    func measure(_ label: String, budget: Double? = nil, _ work: () -> Void) -> Double {
        let elapsed = milliseconds(work)
        report(label, elapsed, budget: budget)
        return elapsed
    }

    /// What the machine was doing while it was measured.
    ///
    /// A budget mark is only worth reading if the machine was fit to judge:
    /// the same twins table is 16 ms at a load of 3 and 20.5 at a load of 4,
    /// because allocating its 32 MB costs what the page cache makes it cost.
    /// `Scripts/benchmark.sh` prints this for the same reason; a run driven
    /// straight through `swift test` had no way of saying it.
    static func machineLoad() -> Double {
        var average = loadavg()
        var size = MemoryLayout<loadavg>.size
        guard sysctlbyname("vm.loadavg", &average, &size, nil, 0) == 0 else { return 0 }
        return Double(average.ldavg.0) / Double(average.fscale)
    }

    func reportMachine() {
        let load = Self.machineLoad()
        let caveat = load > 2.5 ? "  ← busy; treat every ✗ below as unproven" : ""
        print(String(format: "\n  load average %.2f%@", load, caveat as NSString))
    }

    /// One figure, in a column, with the promise it was measured against.
    ///
    /// The budget travels with the measurement rather than sitting in a
    /// document nobody has open while they read the output. It does not fail
    /// the run: these go on whatever machine is free under whatever load, and
    /// a benchmark that fails on a busy laptop is one people learn to ignore.
    /// Saying which figures met what was promised is the whole job.
    func report(_ label: String, _ elapsed: Double, budget: Double? = nil, note: String = "") {
        var trailing = note
        if let budget {
            if !trailing.isEmpty { trailing += "  " }
            trailing += elapsed <= budget
                ? String(format: "✓ within %g ms", budget)
                : String(format: "✗ over %g ms", budget)
        }
        let column = label.count >= 26 ? label : label.padding(toLength: 26, withPad: " ", startingAt: 0)
        print(String(format: "  %@ %7.2f ms  %@", column, elapsed, trailing as NSString))
    }

    private static func residentBytes() -> Int64 {
        var info = mach_task_basic_info()
        let size = MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size
        var count = mach_msg_type_number_t(size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int64(info.resident_size) : 0
    }
}

// MARK: - Synthetic trees

extension ThroughputTests {

    /// A million entries without a million files: the query path reads the
    /// columns, so the columns are what has to be a million long.
    static func syntheticInventory(entries: Int) -> Inventory {
        let storage = InventoryStorage()
        storage.reserve(entries + 1)
        storage.appendRoot(name: "Synthetic")
        let extensions = ["mov", "zip", "pdf", "dat", "png", "dmg"]
        var batch = DirectoryBatch(
            node: 0, insidePackage: false, handle: nil, nameBytes: [], entries: [], errorCode: 0
        )
        batch.entries.reserveCapacity(entries)
        let now = Int32(Date().timeIntervalSinceReferenceDate)
        for index in 0..<entries {
            let name = "file-\(index).\(extensions[index % extensions.count])"
            let offset = UInt32(batch.nameBytes.count)
            batch.nameBytes.append(contentsOf: name.utf8)
            batch.entries.append(ScannedEntry(
                nameOffset: offset,
                nameLength: UInt16(name.utf8.count),
                flags: 0,
                kind: FileKindTable.kind(forName: name).rawValue,
                fileID: UInt64(index) + 1,
                logicalSize: Self.syntheticSize(index),
                allocatedSize: Self.syntheticSize(index),
                modified: now - Int32((index &* 97) % 94_608_000)
            ))
        }
        _ = storage.append(batch)
        return storage.finish(root: URL(filePath: "/synthetic"), deviceID: 1)
    }

    /// Mostly small, with a long tail of large files, and dates spread over
    /// three years, so both filters have something to reject and something to
    /// keep. A benchmark where nothing matches measures the wrong thing.
    private static func syntheticSize(_ index: Int) -> Int64 {
        let base = Int64(index % 9973) * 4096
        return index.isMultiple(of: 37) ? base * 512 : base
    }

    /// The same million entries, in a tree with the shape of a real one:
    /// about one node in ten a folder, nested three deep.
    ///
    /// The flat version is right for the filter benchmarks, which walk the
    /// columns, and wrong for anything that walks the tree — a snapshot of a
    /// tree with one folder in it measures nothing.
    static func syntheticTree(entries: Int, mediaShare: Int = 0) -> Inventory {
        let storage = InventoryStorage()
        storage.reserve(entries + 1)
        storage.appendRoot(name: "Synthetic")
        let now = Int32(Date().timeIntervalSinceReferenceDate)
        var identifier: UInt64 = 1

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
                    logicalSize: directories ? 0 : Self.syntheticSize(Int(identifier)),
                    allocatedSize: directories ? 0 : Self.syntheticSize(Int(identifier)),
                    modified: now - Int32((identifier &* 97) % 94_608_000)
                ))
            }
            return storage.append(batch)
        }

        // 40 folders, each with 40 folders, each with files: 1,640 folders for
        // a million entries, which is close to the 9.6% measured on a real
        // home folder once the files are counted.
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
                names: (0..<perLeaf).map { index in
                    // Two in every `mediaShare` are a photo or a video, so the
                    // media benchmarks have the mix a real disk has rather
                    // than a tree that is all one thing.
                    let id = identifier &+ UInt64(index)
                    guard mediaShare > 0 else { return "file-\(id).dat" }
                    switch Int(id) % mediaShare {
                    case 0: return "IMG_\(id).HEIC"
                    case 1: return "clip-\(id).mov"
                    default: return "file-\(id).dat"
                    }
                },
                directories: false
            )
        }
        return storage.finish(root: URL(filePath: "/synthetic"), deviceID: 1)
    }
}
