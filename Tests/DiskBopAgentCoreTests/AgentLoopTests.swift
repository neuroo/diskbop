//
//  AgentLoopTests.swift
//  DiskBopAgentCoreTests
//
//  The agent's loop, driven in this process against a fixture tree.
//
//  This is the part of DiskBop that runs for hours with nobody looking at it,
//  which is exactly why it cannot be the part nobody checks. Everything here
//  is built from a `FixtureTree`, a `disks.json` written by the test and an
//  index the test scans for itself; nothing reads or writes the folder
//  belonging to whoever is running the suite.
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore
@testable import DiskBopAgentCore

@MainActor
@Suite("Agent loop", .serialized)
struct AgentLoopTests {

    // MARK: - Building one

    /// A fixture tree, and DiskBop's folder placed *inside* it.
    ///
    /// Inside on purpose. That is the arrangement the whole design turns on:
    /// somebody authorises their home folder, the container sits within it, so
    /// everything the agent writes lands in the scope it is watching and comes
    /// straight back as a change. A test of the guard against that has to be
    /// built the same way round, or it is testing nothing.
    private struct Scene {
        var fixture: FixtureTree
        var root: URL
        var paths: AgentPaths

        func indexFile(_ identity: VolumeIdentity) -> URL { paths.indexFile(for: identity) }
    }

    /// FSEvents reports the path with every symlink resolved, and the
    /// temporary directory is reached through one — `/var` is a link to
    /// `/private/var`. Scanning `/var/…` and being told about `/private/var/…`
    /// puts every comparison in the agent against a spelling it never sees, so
    /// the test canonicalises first. Nothing in the product needs this: a real
    /// home folder is `/Users/…` with no link in it.
    private func canonical(_ url: URL) -> URL {
        guard let resolved = realpath(url.path(percentEncoded: false), nil) else { return url }
        defer { free(resolved) }
        return URL(filePath: String(cString: resolved), directoryHint: .isDirectory)
    }

    private func scene(_ name: String) throws -> Scene {
        let fixture = try FixtureTree(name: "agent-\(name)")
        let root = canonical(fixture.root)
        let folder = root
            .appending(path: "home/Library/Application Support/DiskBop", directoryHint: .isDirectory)
        let paths = AgentPaths(folder: folder)
        paths.create()
        return Scene(fixture: fixture, root: root, paths: paths)
    }

    private func record(
        _ scene: Scene,
        identity: VolumeIdentity,
        encrypted: Bool = false,
        watching: Bool = true
    ) throws -> DiskRecord {
        DiskRecord(
            identity: identity,
            name: "Fixture",
            subtitle: "External SSD",
            mediaKind: .solidState,
            isEncrypted: encrypted,
            capacity: nil,
            lastSeen: Date(),
            filesUpdatedAt: Date(),
            isWatching: watching,
            // A plain bookmark: a security-scoped one belongs to a code
            // signature, and a test bundle does not share the agent's.
            bookmark: try scene.root.bookmarkData(
                options: [], includingResourceValuesForKeys: nil, relativeTo: nil
            ),
            offloadBookmark: nil,
            note: nil,
            allowances: nil
        )
    }

    private func write(_ records: [DiskRecord], to scene: Scene) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(records).write(to: scene.paths.disksFile, options: .atomic)
    }

    /// The index the app would have left behind after its first scan.
    @discardableResult
    private func writeIndex(for identity: VolumeIdentity, in scene: Scene) throws -> Inventory {
        guard case .success(let result) = Scan.forWatching(root: scene.root) else {
            Issue.record("the fixture tree could not be scanned")
            throw CancellationError()
        }
        try InventorySnapshot.write(result.inventory, to: scene.indexFile(identity))
        return result.inventory
    }

    /// Waits for something the agent does on its own.
    ///
    /// It is not this test's business how long that takes: FSEvents coalesces
    /// for a second before it wakes anybody, and the debounce runs after that.
    /// So the condition is polled and the deadline is a failure, never a
    /// sleep somebody guessed at.
    private func until(
        _ what: String,
        within seconds: Double = 12,
        _ condition: @MainActor () throws -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if try condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("timed out waiting for \(what)")
        throw CancellationError()
    }

    private func entryCount(in scene: Scene, for identity: VolumeIdentity) -> Int? {
        AgentStatus.read(from: scene.paths.statusFile)?.entry(for: identity)?.entryCount
    }

    // MARK: - What it takes up

    @Test("it takes up a watched disk that has an index")
    func takesUpADiskWithAnIndex() async throws {
        var scene = try scene("takes-up")
        defer { scene.fixture.remove() }
        try scene.fixture.file("footage/one.bin", bytes: 4096)

        let identity = VolumeIdentity(uuid: "fixture-takes-up")
        try writeIndex(for: identity, in: scene)
        try write([record(scene, identity: identity)], to: scene)

        let agent = Agent(paths: scene.paths)
        defer { agent.stop() }
        #expect(await agent.start() == .running)

        #expect(agent.disks[identity] != nil)
        let status = try #require(AgentStatus.read(from: scene.paths.statusFile))
        #expect(status.entry(for: identity) != nil)
        #expect(status.pid == ProcessInfo.processInfo.processIdentifier)
    }

    @Test("The agent honours the app scan ceiling and keeps changes queued under pressure")
    func scanLimitAndPressure() async throws {
        var scene = try scene("pressure")
        defer { scene.fixture.remove() }
        try scene.fixture.file("one.bin", bytes: 4096)
        let identity = VolumeIdentity(uuid: "fixture-pressure")
        try writeIndex(for: identity, in: scene)
        var saved = try record(scene, identity: identity)
        saved.maximumEntries = 10_000_000
        try write([saved], to: scene)
        let agent = Agent(paths: scene.paths)
        defer { agent.stop() }
        let disk = try controlledDisk(identity, in: scene, agent: agent)
        #expect(disk.scanOptions.maximumEntries == 10_000_000)
        agent.memoryPressureChanged(.critical)
        try scene.fixture.file("two.bin", bytes: 4096)
        agent.absorb(.init(directories: [scene.root.path], needsFullReconciliation: false), for: identity)
        #expect(disk.refreshTask == nil)
        #expect(!disk.pending.isEmpty)
        agent.memoryPressureChanged(.normal)
        try await until("agent resumed work") {
            let path = scene.root.appending(path: "two.bin").path
            return ChildIndex(disk.inventory).node(for: path, in: disk.inventory) != nil
        }
        saved.maximumEntries = 1_000_000
        try write([saved], to: scene)
        await agent.adopt()
        #expect(agent.disks[identity]?.scanOptions.maximumEntries == 1_000_000)
    }

    @Test("and skips one with no index, because there is nothing to keep current")
    func skipsADiskWithNoIndex() async throws {
        var scene = try scene("no-index")
        defer { scene.fixture.remove() }
        try scene.fixture.file("footage/one.bin", bytes: 4096)

        // Watched, mounted, bookmarked — and never scanned. The first walk of
        // a disk is work somebody asked for and can watch happen, so it
        // belongs to the app; this process never starts one behind their back.
        let identity = VolumeIdentity(uuid: "fixture-never-scanned")
        try write([record(scene, identity: identity)], to: scene)

        let agent = Agent(paths: scene.paths)
        defer { agent.stop() }
        #expect(await agent.start() == .nothingToDo)
        #expect(agent.disks.isEmpty)
    }

    @Test("an encrypted disk is never taken up, index file or no index file")
    func neverTakesUpAnEncryptedDisk() async throws {
        var scene = try scene("encrypted")
        defer { scene.fixture.remove() }
        try scene.fixture.file("footage/one.bin", bytes: 4096)

        // An index file that should not exist for an encrypted disk, put there
        // deliberately: rule 6 has to hold because of what the agent refuses
        // to do, not because of what it happens not to find.
        let identity = VolumeIdentity(uuid: "fixture-locked")
        try writeIndex(for: identity, in: scene)
        try write([record(scene, identity: identity, encrypted: true)], to: scene)

        let agent = Agent(paths: scene.paths)
        defer { agent.stop() }
        #expect(await agent.start() == .nothingToDo)
        #expect(agent.disks[identity] == nil)

        // And it is named nowhere: an index is filenames in the clear, and a
        // status entry would say what is on a disk that is supposed to be
        // unreadable once it locks.
        #expect(AgentStatus.read(from: scene.paths.statusFile) == nil)
    }

    @Test("The helper catches a change between the saved scan and startup")
    func whileClosed() async throws {
        var scene = try scene("closed")
        defer { scene.fixture.remove() }
        try scene.fixture.file("footage/one.bin", bytes: 4_096)
        let identity = VolumeIdentity(uuid: "fixture-closed")
        let before = try writeIndex(for: identity, in: scene)
        try write([record(scene, identity: identity)], to: scene)
        try scene.fixture.file("footage/two.bin", bytes: 8_192)
        try await Task.sleep(for: .milliseconds(500))
        let agent = Agent(paths: scene.paths)
        defer { agent.stop() }
        #expect(await agent.start() == .running)
        let generation = try #require(agent.disks[identity]?.inventory.generation)
        try await until("offline edit to join the existing index") {
            entryCount(in: scene, for: identity) == before.count + 1
        }
        let updated = try #require(agent.disks[identity]?.inventory)
        #expect(updated.generation == generation)
        #expect(ChildIndex(updated).node(for: updated.rootPath + "/footage/two.bin", in: updated) != nil)
    }

    // MARK: - Keeping it current

    @Test("a file appearing in the tree reaches the index on disk and the status file")
    func aChangeReachesTheIndexOnDisk() async throws {
        var scene = try scene("refresh")
        defer { scene.fixture.remove() }
        try scene.fixture.file("footage/one.bin", bytes: 4096)

        let identity = VolumeIdentity(uuid: "fixture-refresh")
        let before = try writeIndex(for: identity, in: scene)
        try write([record(scene, identity: identity)], to: scene)

        let agent = Agent(paths: scene.paths)
        defer { agent.stop() }
        #expect(await agent.start() == .running)
        #expect(entryCount(in: scene, for: identity) == before.count)

        try scene.fixture.file("footage/two.bin", bytes: 8192)

        try await until("the new file to reach the index on disk") {
            entryCount(in: scene, for: identity) == before.count + 1
        }

        // Not just the count: the file itself, read back from the index the
        // app would open on its next launch.
        let written = try InventorySnapshot.read(from: scene.indexFile(identity))
        let names = (0..<written.count).map { written.name(of: $0) }
        #expect(names.contains("two.bin"))
        #expect(agent.refreshCount >= 1)
    }

    // MARK: - The one that matters

    @Test("the agent's own write of the index does not start another refresh")
    func itsOwnWriteIsNotNews() async throws {
        var scene = try scene("self-feedback")
        defer { scene.fixture.remove() }
        try scene.fixture.file("footage/one.bin", bytes: 4096)

        let identity = VolumeIdentity(uuid: "fixture-self-feedback")
        let before = try writeIndex(for: identity, in: scene)
        try write([record(scene, identity: identity)], to: scene)

        let agent = Agent(paths: scene.paths)
        defer { agent.stop() }
        #expect(await agent.start() == .running)

        // The agent's folder is inside the watched tree, so writing the index
        // lands in the scope it is watching and arrives back as a change. Left
        // unguarded this rewrites the file forever — 273 MB every few seconds
        // at 1.6% of a core in the app, and silently here, because nobody is
        // looking at this process.
        #expect(scene.paths.ownPath.hasPrefix(scene.root.path(percentEncoded: false)))

        // Wait for the change to be picked up, on its own terms — by the file
        // turning up in the index, rather than by a count, so that a runaway
        // agent still gets here and is caught below by what it does next
        // instead of by this timing out.
        try scene.fixture.file("footage/two.bin", bytes: 8192)
        try await until("the new file to reach the index on disk") {
            let written = try InventorySnapshot.read(from: scene.indexFile(identity))
            return (0..<written.count).contains { written.name(of: $0) == "two.bin" }
        }
        // Long enough for FSEvents to have coalesced that write and delivered
        // it twice over.
        try await Task.sleep(for: .seconds(4))

        // One change, one write. Not "eventually settles" — once. A guard that
        // is not working rewrites this file for as long as the process runs.
        #expect(
            agent.indexWriteCount == 1,
            "the index was written \(agent.indexWriteCount) times for one change"
        )

        // And the decisive one, stated as the invariant rather than as a count
        // of events: not one of the files this process writes may ever enter
        // the index. They are inside the watched tree, so the only thing
        // keeping them out is the guard.
        let inventory = try #require(agent.disks[identity]?.inventory)
        let names = Set((0..<inventory.count).map { inventory.name(of: $0) })
        #expect(names.contains("two.bin"))
        #expect(!names.contains("status.json"))
        #expect(!names.contains("agent.lock"))
        #expect(!names.contains { $0.hasSuffix(".idx") })
        #expect(inventory.count == before.count + 1)
        #expect(entryCount(in: scene, for: identity) == before.count + 1)
    }

    // MARK: - Only one of them

    @Test("the lock is refused while it runs and granted once it stops")
    func theLockIsHeldForTheLoopsLifetime() async throws {
        var scene = try scene("lock")
        defer { scene.fixture.remove() }
        try scene.fixture.file("footage/one.bin", bytes: 4096)

        let identity = VolumeIdentity(uuid: "fixture-lock")
        try writeIndex(for: identity, in: scene)
        try write([record(scene, identity: identity)], to: scene)

        #expect(!AgentLock.isHeld(at: scene.paths.lockFile))

        let agent = Agent(paths: scene.paths)
        #expect(await agent.start() == .running)
        #expect(AgentLock.isHeld(at: scene.paths.lockFile))

        // A second agent on the same folder finds the lock taken and says so
        // rather than walking the same tree alongside the first.
        let second = Agent(paths: scene.paths)
        #expect(await second.start() == .alreadyRunning)
        #expect(agent.disks[identity] != nil, "the first agent was disturbed by the second")

        agent.stop()
        // The kernel drops the lock with the claim, so the app is free to take
        // the work back the instant this process ends — however it ends.
        #expect(!AgentLock.isHeld(at: scene.paths.lockFile))
        // And the status file goes, because one that outlives its agent would
        // name indexes nobody is keeping current.
        #expect(AgentStatus.read(from: scene.paths.statusFile) == nil)
    }

    @Test("losing its last disk finishes the loop rather than leaving it watching nothing")
    func lettingGoOfTheLastDiskFinishes() async throws {
        var scene = try scene("last-disk")
        defer { scene.fixture.remove() }
        try scene.fixture.file("footage/one.bin", bytes: 4096)

        let identity = VolumeIdentity(uuid: "fixture-last-disk")
        try writeIndex(for: identity, in: scene)
        try write([record(scene, identity: identity)], to: scene)

        let agent = Agent(paths: scene.paths)
        defer { agent.stop() }
        var finished = false
        agent.onFinished = { finished = true }
        #expect(await agent.start() == .running)

        agent.letGo(identity)

        // `main.swift` is what turns this into `exit`. Keeping that decision
        // out of the loop is what lets this test run at all.
        #expect(finished)
        #expect(agent.disks.isEmpty)
        #expect(!AgentLock.isHeld(at: scene.paths.lockFile))
    }
}

extension AgentLoopTests {
    /// Drive memory and folder events explicitly. Subscribing to the host's
    /// pressure notifications or replaying FSEvents here races the sequence
    /// under test. Startup, replay and live delivery have their own tests.
    private func controlledDisk(
        _ identity: VolumeIdentity, in scene: Scene, agent: Agent
    ) throws -> WatchedDisk {
        let file = scene.indexFile(identity)
        let records = DiskRecord.read(from: scene.paths.disksFile)
        let saved = try #require(records.first { $0.identity == identity })
        let index = try InventorySnapshot.read(from: file)
        let disk = try #require(WatchedDisk(record: saved, indexFile: file, inventory: index))
        disk.indexWrittenAt = agent.modificationDate(of: file)
        agent.disks[identity] = disk
        return disk
    }

    @Test("The helper defers its last save during memory pressure and resumes once")
    func deferredWrite() async throws {
        var scene = try scene("delayed-save")
        defer { scene.fixture.remove() }
        try scene.fixture.file("work/before", bytes: 64)
        let identity = VolumeIdentity(uuid: "fixture-delayed-save")
        let prior = try writeIndex(for: identity, in: scene)
        try write([record(scene, identity: identity)], to: scene)
        let agent = Agent(paths: scene.paths)
        defer { agent.stop() }
        let disk = try controlledDisk(identity, in: scene, agent: agent)
        disk.indexSavedAt = Date().addingTimeInterval(1 - IndexUpkeep.indexSaveInterval)
        let writes = agent.indexWriteCount
        try scene.fixture.file("work/after", bytes: 128)
        disk.pending = [prior.rootPath + "/work"]
        await agent.applyPendingChanges(for: identity)
        let queued = try #require(disk.saveTask)
        agent.memoryPressureChanged(.warning)
        await queued.value
        #expect(disk.saveDeferred && agent.indexWriteCount == writes)
        agent.memoryPressureChanged(.normal)
        agent.memoryPressureChanged(.normal)
        try await until("one save after the warning") { agent.indexWriteCount > writes }
        #expect(agent.indexWriteCount == writes + 1 && disk.saveTask == nil && !disk.saveDeferred)
        let current = try InventorySnapshot.read(from: scene.indexFile(identity))
        #expect(ChildIndex(current).node(for: prior.rootPath + "/work/after", in: current) != nil)
    }

    private func checkReplacement(in disk: WatchedDisk, agent: Agent) async throws {
        let original = disk.inventory.generation
        try await until("one replacement scan") { agent.indexWriteCount == 1 }
        let updated = disk.inventory
        #expect(updated.generation != original)
        #expect(ChildIndex(updated).node(for: updated.rootPath + "/new/arrived", in: updated) != nil)
        // A late folder event for the same file must not start a second scan.
        let folder = FileChanges(directories: [updated.rootPath + "/new"], needsFullReconciliation: false)
        agent.absorb(folder, for: disk.identity)
        try await until("the last folder events to drain") {
            disk.pending.isEmpty && disk.token == nil && disk.refreshTask == nil
        }
        #expect(agent.refreshCount == 1)
        #expect(!disk.wantsReconciliation && agent.indexWriteCount == 1)
        #expect(disk.inventory.generation == updated.generation)
    }

    @Test("An excessive watch backlog becomes one scan after memory recovers")
    func excessiveBacklog() async throws {
        var scene = try scene("burst")
        defer { scene.fixture.remove() }
        let identity = VolumeIdentity(uuid: "fixture-burst")
        try writeIndex(for: identity, in: scene)
        try write([record(scene, identity: identity)], to: scene)
        let agent = Agent(paths: scene.paths)
        defer { agent.stop() }
        let disk = try controlledDisk(identity, in: scene, agent: agent)
        agent.memoryPressureChanged(.warning)
        let burst = FileChanges(
            directories: (0...IndexUpkeep.pendingLimit).map { scene.root.path + "/d\($0)" },
            needsFullReconciliation: false
        )
        agent.absorb(burst, for: identity)
        agent.absorb(burst, for: identity)
        #expect(disk.wantsReconciliation && disk.pending.isEmpty)
        #expect(disk.refreshTask == nil)
        try scene.fixture.file("new/arrived", bytes: 43)
        agent.memoryPressureChanged(.normal)
        try await checkReplacement(in: disk, agent: agent)
    }

    @Test("The helper keeps a single delayed scan and eventually picks up the newest files")
    func pacedRetry() async throws {
        var scene = try scene("paced")
        defer { scene.fixture.remove() }
        let identity = VolumeIdentity(uuid: "fixture-paced")
        try writeIndex(for: identity, in: scene)
        try write([record(scene, identity: identity)], to: scene)
        let agent = Agent(paths: scene.paths)
        defer { agent.stop() }
        let disk = try controlledDisk(identity, in: scene, agent: agent)
        let now = ContinuousClock.now
        disk.refreshPacing.finishedScan(entries: 5_000_000, started: now, now: now)
        let change = FileChanges(directories: [], needsFullReconciliation: true)
        for _ in 0..<20 { agent.absorb(change, for: identity) }
        #expect(disk.wantsReconciliation && disk.refreshTask != nil)
        try scene.fixture.file("new/arrived", bytes: 43)
        try await Task.sleep(for: .milliseconds(700))
        #expect(disk.wantsReconciliation && agent.indexWriteCount == 0)
        agent.memoryPressureChanged(.warning)
        #expect(disk.refreshTask == nil)
        let earlier = now - .seconds(61)
        disk.refreshPacing.finishedScan(entries: 5_000_000, started: earlier, now: earlier)
        agent.memoryPressureChanged(.normal)
        try await checkReplacement(in: disk, agent: agent)
    }
}
