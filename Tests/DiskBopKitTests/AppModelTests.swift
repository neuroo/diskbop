//
//  AppModelTests.swift
//  DiskBopKitTests
//
//  The lifecycle rules a disk depends on: who owns the work running on it,
//  what is let go of when it is unplugged, and what is picked up again when it
//  comes back.
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore
@testable import DiskBopKit

@MainActor
@Suite("App model", .serialized)
struct AppModelTests {

    /// Settings and indexes go to a scratch home, never the real one.
    init() { ModelFixtures.useScratchHome() }

    private func volume(_ name: String, at url: URL?, encrypted: Bool = false) -> DiscoveredVolume {
        ModelFixtures.volume(name, at: url, encrypted: encrypted)
    }

    private func mountedDisk(at root: URL, name: String = "Audit") -> Disk {
        ModelFixtures.mountedDisk(at: root, name: name)
    }

    private func showing(_ disk: Disk, in model: AppModel) {
        ModelFixtures.showing(disk, in: model)
    }

    // MARK: - Who owns the work

    @Test("work arriving while a scan runs waits for it instead of taking the disk")
    func refreshDoesNotStealADiskFromAScan() async throws {
        var fixture = try FixtureTree(name: "model-ownership")
        defer { fixture.remove() }
        try fixture.file("a/one.bin", bytes: 4096)

        let model = AppModel(settings: .temporary())
        let disk = mountedDisk(at: fixture.root)
        model.adopt([disk])
        await model.scan(disk)
        try #require(disk.inventory != nil)

        // A scan is in flight and holds the disk's token.
        let scanToken = ScanToken()
        disk.scanToken = scanToken
        disk.phase = .reading(entries: 12, directory: "a")

        var outcome = TrashOutcome()
        outcome.moved = [fixture.root.appending(path: "a/one.bin").path(percentEncoded: false)]
        await model.absorb(outcome, for: disk)

        // Taking the token from under a running scan made the scan unable to
        // write its result *or* clear `phase`, and the card then read
        // "Updating files…" until the app was relaunched.
        #expect(disk.scanToken === scanToken, "the scan's claim on the disk was taken away")
        #expect(!scanToken.isCancelled, "the running scan was cancelled by a refresh")
        #expect(disk.phase != nil)

        // And the scan can still finish and clear the disk.
        disk.phase = nil
        disk.scanToken = nil
        #expect(disk.state == .watching)
    }

    @Test("a refresh leaves the disk holding a map, not a hole where one was")
    func refreshKeepsTheChildIndex() async throws {
        var fixture = try FixtureTree(name: "model-child-index")
        defer { fixture.remove() }
        try fixture.file("a/one.bin", bytes: 4096)

        let model = AppModel(settings: .temporary())
        let disk = mountedDisk(at: fixture.root)
        showing(disk, in: model)
        await model.scan(disk)
        try #require(disk.inventory != nil)

        try fixture.file("a/two.bin", bytes: 8192)
        model.absorb(
            FileChanges(
                directories: [fixture.root.appending(path: "a").path(percentEncoded: false)],
                needsFullReconciliation: false
            ),
            for: disk.identity
        )
        await model.applyPendingChanges(for: disk.identity)

        // The refresh walked down a map to do its work; handing it back is
        // what stops the next one building the same thing again. And it has to
        // describe the index it came back with, not the one that went in.
        let inventory = try #require(disk.inventory)
        let map = try #require(disk.childIndex)
        let rebuilt = ChildIndex(inventory)
        let disagreement = (0..<inventory.count).first { node in
            Array(map.children(of: Int32(node))) != Array(rebuilt.children(of: Int32(node)))
        }
        #expect(disagreement == nil)
        #expect(map.node(for: fixture.root.appending(path: "a/two.bin")
            .path(percentEncoded: false), in: inventory) != nil)
    }

    @Test("a scan that finishes leaves the disk usable")
    func scanClearsItsPhase() async throws {
        var fixture = try FixtureTree(name: "model-scan")
        defer { fixture.remove() }
        try fixture.grow(directories: 4, filesPerDirectory: 4, bytes: 512)

        let model = AppModel(settings: .temporary())
        let disk = mountedDisk(at: fixture.root)
        model.adopt([disk])
        await model.scan(disk)

        #expect(disk.phase == nil)
        #expect(disk.scanToken == nil)
        #expect(disk.inventory != nil)
        #expect(disk.filesUpdatedAt != nil)
        #expect(!disk.state.isBusy)
        #expect(disk.state == .watching)
    }

    // MARK: - Coming and going

    @Test("a disk that is unplugged lets go of everything it was holding")
    func unmountReleasesEverything() async throws {
        var fixture = try FixtureTree(name: "model-unmount")
        defer { fixture.remove() }
        try fixture.file("a.bin", bytes: 1024)

        let model = AppModel(settings: .temporary())
        let disk = mountedDisk(at: fixture.root, name: "Audit unmount")
        disk.grant = FolderAccess.Grant(url: fixture.root)
        model.adopt([disk])
        await model.scan(disk)

        let token = ScanToken()
        disk.scanToken = token
        // The volume goes away; discovery no longer finds it.
        disk.volume = volume("Audit unmount", at: nil)
        model.releaseForTesting(disk)

        #expect(token.isCancelled, "a scan was left walking a path that is gone")
        #expect(disk.grant == nil, "the security-scoped grant was never handed back")
        // The stale URL is the one with teeth: access is only restored when it
        // is nil, so a disk that comes back at a different mount point would
        // keep the dead path and fail every scan.
        #expect(disk.accessURL == nil)
        #expect(disk.watcher == nil)
        #expect(disk.state == .disconnected)
    }

    @Test("a disk that was being read when it was unplugged reads as disconnected")
    func unmountDuringScanIsNotBusy() throws {
        let disk = Disk(volume: volume("Audit", at: nil))
        disk.phase = .reading(entries: 500, directory: "somewhere")
        // Reporting it busy would leave the window offering "Stop" for work
        // that is not running, and no way back.
        #expect(disk.state == .disconnected)
        #expect(!disk.state.isBusy)
    }

    @Test("switching file updates off stops what was already scheduled")
    func pausingCancelsScheduledWork() async throws {
        var fixture = try FixtureTree(name: "model-pause")
        defer { fixture.remove() }
        try fixture.file("a.bin", bytes: 1024)

        let model = AppModel(settings: .temporary())
        let disk = mountedDisk(at: fixture.root, name: "Audit pause")
        model.adopt([disk])
        await model.scan(disk)

        model.setFileUpdatesPaused(true, for: disk)
        #expect(disk.watcher == nil)
        #expect(disk.state == .paused)
        // A refresh firing after the switch was thrown would rewrite the very
        // index the person had just paused.
        #expect(!model.hasScheduledWorkForTesting(disk))
    }

    // MARK: - Moving things to the Trash

    @Test("with confirmation on, nothing moves until it is confirmed")
    func trashAsksFirst() async throws {
        var fixture = try FixtureTree(name: "model-trash-ask")
        defer { fixture.remove() }
        try fixture.file("doomed.bin", bytes: 900_000)

        let model = AppModel(settings: .temporary())
        let disk = mountedDisk(at: fixture.root, name: "Audit trash ask")
        showing(disk, in: model)
        await model.scan(disk)
        model.settings.confirmsBeforeTrash = true

        let inventory = try #require(disk.inventory)
        let node = try #require(
            (1..<inventory.count).first { inventory.name(of: $0) == "doomed.bin" }
        )
        model.requestTrash([Int32(node)])

        // On screen, and still on disk.
        #expect(model.pendingTrash.count == 1)
        #expect(model.pendingTrash.first?.name == "doomed.bin")
        #expect(FileManager.default.fileExists(atPath: fixture.root.appending(path: "doomed.bin").path))

        model.cancelPendingTrash()
        #expect(model.pendingTrash.isEmpty)
        #expect(FileManager.default.fileExists(atPath: fixture.root.appending(path: "doomed.bin").path))
    }

    @Test("with confirmation off, it goes straight to the Trash")
    func trashCanSkipTheQuestion() async throws {
        var fixture = try FixtureTree(name: "model-trash-skip")
        defer { fixture.remove() }
        try fixture.file("diskbop-test-direct.bin", bytes: 900_000)

        let model = AppModel(settings: .temporary())
        let disk = mountedDisk(at: fixture.root, name: "Audit trash skip")
        showing(disk, in: model)
        await model.scan(disk)
        model.trashDestination = ModelFixtures.trash(in: fixture.root)
        model.settings.confirmsBeforeTrash = false

        let inventory = try #require(disk.inventory)
        let node = try #require(
            (1..<inventory.count).first { inventory.name(of: $0) == "diskbop-test-direct.bin" }
        )
        let items = ReviewSelection.items(for: [Int32(node)], in: inventory)
        await model.moveToTrash(items)

        #expect(model.pendingTrash.isEmpty)
        #expect(model.lastOutcome?.moved.count == 1)
        #expect(!FileManager.default.fileExists(
            atPath: fixture.root.appending(path: "diskbop-test-direct.bin").path
        ))
        // The index caught up without a rescan, so the row is gone from the list.
        #expect(!model.results.nodes.contains(Int32(node)))
    }

    @Test("small files are left out, and counted")
    func sizeFloorHidesAndReports() async throws {
        var fixture = try FixtureTree(name: "model-floor")
        defer { fixture.remove() }
        try fixture.file("big.bin", bytes: 900_000)
        try fixture.file("tiny-one.bin", bytes: 40)
        try fixture.file("tiny-two.bin", bytes: 40)

        let model = AppModel(settings: .temporary())
        let disk = mountedDisk(at: fixture.root, name: "Audit floor")
        showing(disk, in: model)
        model.settings.minimumVisibleBytes = 500 << 10
        await model.scan(disk)

        #expect(model.results.nodes.count == 1)
        // Left out is not the same as not there: the count is what stops a
        // short list being mistaken for a complete one.
        #expect(model.results.hiddenBelowFloor == 2)

        model.settings.minimumVisibleBytes = 0
        model.runQuery()
        #expect(model.results.nodes.count == 3)
        #expect(model.results.hiddenBelowFloor == 0)
    }

    @Test("DiskBop's own writes are not news")
    func ownWritesAreIgnored() throws {
        let model = AppModel(settings: .temporary())
        let own = try #require(AppSupport.ownPath)

        // Saving the index lands inside the app's container, and the container
        // is inside the home folder someone is most likely to have authorised.
        // Treated as a change, it triggers a refresh, which saves the index
        // again — which rewrote a 273 MB file every few seconds, forever.
        // Two assertions, and the second is the one that matters.
        //
        // `ownPath` ended in a slash for the life of this app, because
        // `path(percentEncoded:)` puts one on a URL built with `.isDirectory`.
        // FSEvents never reports one, so nothing DiskBop wrote was ever
        // recognised as its own and the loop above was running the whole time.
        // The test that was here agreed with the bug: it built its paths by
        // appending to `ownPath`, so "DiskBop//Indexes" matched a prefix of
        // "DiskBop//" and passed either way.
        #expect(!own.hasSuffix("/"), "an own path with a trailing slash matches nothing")

        // So these are spelled through a URL, the way the filesystem and
        // FSEvents spell them, rather than by gluing "/Indexes" onto the
        // string under test. A URL normalises the double slash away, which is
        // exactly what the old test did not do.
        let folder = URL(filePath: own, directoryHint: .isDirectory)
        let indexes = folder
            .appending(path: "Indexes", directoryHint: .notDirectory)
            .path(percentEncoded: false)
        let indexFile = folder
            .appending(path: "Indexes/uuid-ABC.idx", directoryHint: .notDirectory)
            .path(percentEncoded: false)
        #expect(model.isOurs(own))
        #expect(model.isOurs(indexes))
        #expect(model.isOurs(indexFile))

        // And a folder that merely starts with the same characters is not ours.
        #expect(!model.isOurs(own + "-elsewhere"))
        #expect(!model.isOurs("/Users/someone/Movies"))
    }

    @Test("an index is not rewritten on every change")
    func indexSavingIsThrottled() async throws {
        var fixture = try FixtureTree(name: "model-index-throttle")
        defer { fixture.remove() }
        try fixture.file("a.bin", bytes: 900_000)

        let model = AppModel(settings: .temporary())
        let disk = mountedDisk(at: fixture.root, name: "Audit throttle")
        showing(disk, in: model)
        await model.scan(disk)

        // The scan's own result is written immediately; anything straight
        // after it is not, because the file exists to make the next launch
        // fast and nothing else.
        let afterScan = try #require(disk.indexSavedAt)
        await model.saveIndex(for: disk)
        #expect(disk.indexSavedAt == afterScan)

        await model.saveIndex(for: disk, force: true)
        #expect(try #require(disk.indexSavedAt) > afterScan)
    }

    // MARK: - Getting about

    @Test("opening a folder shows what is in it, and the way back")
    func navigationGoesInAndOut() async throws {
        var fixture = try FixtureTree(name: "model-navigate")
        defer { fixture.remove() }
        try fixture.file("Media/Selects/one.mov", bytes: 900_000)
        try fixture.file("Media/two.mov", bytes: 900_000)

        let model = AppModel(settings: .temporary())
        let disk = mountedDisk(at: fixture.root, name: "Audit navigate")
        showing(disk, in: model)
        await model.scan(disk)
        let inventory = try #require(disk.inventory)

        #expect(model.trail == [0])
        #expect(!model.canGoUp)
        let media = try #require((1..<inventory.count).first { inventory.name(of: $0) == "Media" })

        model.open(folder: Int32(media))
        #expect(model.trail.count == 2)
        #expect(model.canGoUp)
        #expect(Set(model.results.nodes.map { inventory.name(of: Int($0)) }) == ["Selects", "two.mov"])

        model.goUp()
        #expect(model.trail == [0])
        #expect(model.results.nodes.map { inventory.name(of: Int($0)) } == ["Media"])
    }

    @Test("the arrow keys walk the list without choosing anything")
    func keyboardMovesWithoutSelecting() async throws {
        var fixture = try FixtureTree(name: "model-keys")
        defer { fixture.remove() }
        try fixture.file("a.bin", bytes: 900_000)
        try fixture.file("b.bin", bytes: 800_000)

        let model = AppModel(settings: .temporary())
        let disk = mountedDisk(at: fixture.root, name: "Audit keys")
        showing(disk, in: model)
        await model.scan(disk)
        let inventory = try #require(disk.inventory)

        // From nothing, down lands on the first row: the arrows work the
        // moment the list appears, without clicking a row first.
        model.moveFocus(by: 1)
        #expect(model.focusedNode == model.results.nodes.first)
        model.moveFocus(by: 1)
        #expect(model.focusedNode == model.results.nodes.last)
        // And it stops at the end rather than wrapping.
        model.moveFocus(by: 1)
        #expect(model.focusedNode == model.results.nodes.last)

        // Moving is not choosing.
        #expect(model.review.isEmpty)
        model.toggleFocusedInReview()
        #expect(model.review.count == 1)
        #expect(model.review.contains(node: try #require(model.focusedNode), in: inventory))
    }

    @Test("a permission message survives another disk being plugged in")
    func failuresAreNotWipedByDiscovery() async throws {
        let model = AppModel(settings: .temporary())
        let disk = Disk(volume: volume("Audit failure", at: URL(filePath: "/nowhere-at-all")))
        disk.accessURL = URL(filePath: "/nowhere-at-all")
        model.adopt([disk])

        await model.scan(disk)
        let message = try #require(disk.failure)
        #expect(!message.isEmpty)

        // Keep the failed mount present during the unrelated connection.
        let other = volume("Other", at: URL(filePath: "/another-test-volume"))
        await model.applyVolumes([disk.volume, other], readCapacity: false)
        #expect(model.disks.contains { $0 === disk })
        #expect(disk.failure == message)
        await model.applyVolumes([disk.volume], readCapacity: false)
        #expect(disk.failure == message)

        // On actual disconnect the old access error no longer applies.
        await model.applyVolumes([], readCapacity: false)
        #expect(disk.isRememberedOnly)
        #expect(disk.failure == nil)
    }

    /// Setting a filter has to have narrowed the list by the time `runQuery`
    /// returns, because every one of its two dozen callers is a redraw that
    /// happens straight afterwards. Nothing in the app waits for an answer.
    @MainActor
    @Test("a filter has narrowed the list before runQuery returns")
    func filteringIsDoneWhenItReturns() async throws {
        var fixture = try FixtureTree(name: "model-filter")
        defer { fixture.remove() }
        try fixture.file("big.bin", bytes: 4_000_000)
        try fixture.file("small.bin", bytes: 900_000)

        let model = AppModel(settings: .temporary())
        let disk = mountedDisk(at: fixture.root, name: "Audit filter")
        showing(disk, in: model)
        await model.scan(disk)
        #expect(model.results.nodes.count == 2)

        model.query.minimumBytes = 2_000_000
        model.runQuery()

        let inventory = try #require(disk.inventory)
        #expect(model.results.nodes.count == 1)
        #expect(model.results.nodes.map { inventory.name(of: Int($0)) } == ["big.bin"])
    }
}

@MainActor
@Suite("The map a screen is handed", .serialized)
struct ChildIndexOwnershipTests {

    init() { ModelFixtures.useScratchHome() }

    /// A scan assigns the new inventory and then awaits its new map. For the
    /// length of that await the disk holds an inventory and a map that do not
    /// go together, and a screen redrawing in that window reads it — which is
    /// a read off the end of a column, not a wrong list. It segfaulted the app.
    @Test("a map that does not account for the disk's index is never handed out")
    func staleMapsAreRebuilt() async throws {
        var big = try FixtureTree(name: "ownership-big")
        defer { big.remove() }
        for index in 0..<40 { try big.file("a/file-\(index).bin", bytes: 4_096) }

        var small = try FixtureTree(name: "ownership-small")
        defer { small.remove() }
        try small.file("a/one.bin", bytes: 4_096)

        let model = AppModel(settings: .temporary())
        let disk = ModelFixtures.mountedDisk(at: small.root)
        model.adopt([disk])
        await model.scan(disk)
        let inventory = try #require(disk.inventory)

        // The map from the other, larger tree, put where a mid-scan window
        // would leave it.
        let foreign = try ChildIndex(Scan.run(root: big.root).get().inventory)
        disk.childIndex = foreign
        let handed = model.childIndex(for: disk)

        #expect(handed.accounts(for: inventory))
        #expect(disk.childIndex?.accounts(for: inventory) == true, "and it was put back")
    }
}
