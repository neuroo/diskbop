//
//  AgentBridgeTests.swift
//  DiskBopKitTests
//
//  Who is keeping a disk current. Exactly one process at a time: two watchers
//  on one tree do the work twice and write over each other's answers, and the
//  failure is silent in both directions — nobody watching looks the same from
//  the window as somebody watching.
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore
@testable import DiskBopKit

@MainActor
@Suite("Agent bridge", .serialized)
struct AgentBridgeTests {

    /// Everything this suite writes goes to a scratch folder of its own. It
    /// must never read the status of an agent actually running on the machine
    /// the tests are on, or the answer depends on the developer's Mac.
    init() {
        let scratch = FileManager.default.temporaryDirectory
            .appending(path: "diskbop-agent-tests", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        setenv("CFFIXED_USER_HOME", scratch.path(percentEncoded: false), 1)
    }

    private func folder(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "diskbop-bridge-\(name)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func volume(_ name: String, at url: URL?, encrypted: Bool = false) -> DiscoveredVolume {
        DiscoveredVolume(
            identity: VolumeIdentity(uuid: name),
            url: url,
            name: name,
            connection: .external,
            mediaKind: .solidState,
            format: "APFS",
            isReadOnly: false,
            isEncrypted: encrypted,
            isRoot: false
        )
    }

    private func mountedDisk(at root: URL, name: String) -> Disk {
        let disk = Disk(volume: volume(name, at: root))
        disk.accessURL = root
        disk.isWatching = true
        return disk
    }

    /// A bridge pointed at a scratch folder, with a status file already in it
    /// and a real lock held for as long as the test wants an agent to exist.
    ///
    /// The lock is taken rather than faked because that is the thing being
    /// relied on: `flock` is per open file description, so a claim held here
    /// looks exactly like one held by a separate agent process.
    private func bridge(
        in folder: URL,
        status: AgentStatus?,
        running: Bool = true
    ) throws -> (AgentBridge, AgentLock.Claim?) {
        let file = folder.appending(path: "status.json")
        if let status { try status.write(to: file) }
        let lock = folder.appending(path: "agent.lock")
        let claim = running ? AgentLock.Claim(at: lock) : nil
        if running { try #require(claim != nil) }
        let bridge = AgentBridge(statusFile: file, lockFile: lock, indexes: folder)
        bridge.reload()
        return (bridge, claim)
    }

    private func model(with bridge: AgentBridge, indexingWhileClosed: Bool = true) -> AppModel {
        let settings = Settings.temporary()
        settings.keepsIndexingWhileClosed = indexingWhileClosed
        return AppModel(settings: settings, agent: bridge)
    }

    // MARK: - Is there one

    @Test("a live status file is a live agent")
    func liveStatusIsALiveAgent() throws {
        let scratch = try folder("alive")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let identity = VolumeIdentity(uuid: "Studio")
        let (bridge, claim) = try bridge(in: scratch, status: AgentStatus(
            pid: 991,
            writtenAt: Date(),
            disks: [AgentStatus.DiskEntry(identity: identity, entryCount: 12)]
        ))
        // The claim is what makes an agent exist for this test, and it has to
        // outlive the assertions — a release build is free to let go of it at
        // its last use, which would end the agent halfway through.
        defer { withExtendedLifetime(claim) {} }

        #expect(bridge.isAlive)
        #expect(bridge.isKeeping(identity))
        #expect(bridge.entry(for: identity)?.entryCount == 12)
    }

    @Test("no status file at all is no agent")
    func noStatusFileIsNoAgent() throws {
        let scratch = try folder("absent")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let (bridge, claim) = try bridge(in: scratch, status: nil, running: false)
        // The claim is what makes an agent exist for this test, and it has to
        // outlive the assertions — a release build is free to let go of it at
        // its last use, which would end the agent halfway through.
        defer { withExtendedLifetime(claim) {} }
        #expect(!bridge.isAlive)
        #expect(!bridge.isKeeping(VolumeIdentity(uuid: "Studio")))
        #expect(bridge.entry(for: VolumeIdentity(uuid: "Studio")) == nil)
    }

    @Test("an agent with nothing to do is still an agent")
    func anOldStatusFileIsStillBelieved() throws {
        let scratch = try folder("quiet")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let identity = VolumeIdentity(uuid: "Studio")
        // Written a day ago, because nothing on that disk has changed since.
        // That is what a correct agent on a quiet disk looks like, and it is
        // exactly what a heartbeat would have declared dead — which is why
        // liveness is the lock and not the file.
        let (bridge, claim) = try bridge(in: scratch, status: AgentStatus(
            pid: 991,
            writtenAt: Date().addingTimeInterval(-86_400),
            disks: [AgentStatus.DiskEntry(identity: identity)]
        ))
        // The claim is what makes an agent exist for this test, and it has to
        // outlive the assertions — a release build is free to let go of it at
        // its last use, which would end the agent halfway through.
        defer { withExtendedLifetime(claim) {} }
        #expect(bridge.isAlive)
        #expect(bridge.isKeeping(identity))
    }

    @Test("a status file left behind by a process that died is no agent")
    func deadPidIsNoAgent() throws {
        let scratch = try folder("dead")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let identity = VolumeIdentity(uuid: "Studio")
        let (bridge, claim) = try bridge(
            in: scratch,
            status: AgentStatus(
                pid: 991,
                writtenAt: Date(),
                disks: [AgentStatus.DiskEntry(identity: identity)]
            ),
            running: false
        )
        // The claim is what makes an agent exist for this test, and it has to
        // outlive the assertions — a release build is free to let go of it at
        // its last use, which would end the agent halfway through.
        defer { withExtendedLifetime(claim) {} }
        #expect(!bridge.isAlive)
        #expect(!bridge.isKeeping(identity))
    }

    // MARK: - Getting out of its way

    @Test("the app starts no watcher on a disk the agent is keeping current")
    func theAppDefersToALiveAgent() throws {
        var fixture = try FixtureTree(name: "bridge-defers")
        defer { fixture.remove() }
        try fixture.file("a/one.bin", bytes: 4096)
        let scratch = try folder("defers")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let disk = mountedDisk(at: fixture.root, name: "Deferred")
        let (bridge, claim) = try bridge(in: scratch, status: AgentStatus(
            pid: 991,
            writtenAt: Date(),
            disks: [AgentStatus.DiskEntry(identity: disk.identity, entryCount: 4)]
        ))
        // The claim is what makes an agent exist for this test, and it has to
        // outlive the assertions — a release build is free to let go of it at
        // its last use, which would end the agent halfway through.
        defer { withExtendedLifetime(claim) {} }
        let model = model(with: bridge)
        model.adopt([disk])

        model.setWatching(true, for: disk)

        // The watcher is the whole cost: an FSEvents stream on a home folder,
        // plus every refresh it provokes. Two of them is the work done twice.
        #expect(disk.watcher == nil, "the app watched a disk the agent already has")
        #expect(!model.hasScheduledWorkForTesting(disk))
        #expect(model.isAgentKeeping(disk))
    }

    @Test("and takes the work back the moment the agent stops")
    func theAppTakesOverWhenTheAgentStops() throws {
        var fixture = try FixtureTree(name: "bridge-takes-over")
        defer { fixture.remove() }
        try fixture.file("a/one.bin", bytes: 4096)
        let scratch = try folder("takes-over")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let disk = mountedDisk(at: fixture.root, name: "Handed back")
        let file = scratch.appending(path: "status.json")
        try AgentStatus(
            pid: 991,
            writtenAt: Date(),
            disks: [AgentStatus.DiskEntry(identity: disk.identity)]
        ).write(to: file)
        let lock = scratch.appending(path: "agent.lock")
        var claim: AgentLock.Claim? = AgentLock.Claim(at: lock)
        #expect(claim != nil, "the test could not take the lock an agent would hold")
        let bridge = AgentBridge(statusFile: file, lockFile: lock, indexes: scratch)
        bridge.reload()

        let model = model(with: bridge)
        model.adopt([disk])
        model.setWatching(true, for: disk)
        #expect(disk.watcher == nil)
        #expect(claim != nil)

        // The agent stops. The kernel drops its lock, which is the moment the
        // app is free to take the disk back — the status file it leaves or
        // does not leave has nothing to do with it.
        claim = nil
        model.agentChanged()

        #expect(!model.isAgentKeeping(disk))
        #expect(disk.watcher != nil, "nothing picked the disk back up")
        model.stopFileUpdates(for: disk)
    }

    @Test("an agent killed mid-write is gone at once, not in ninety seconds")
    func aKilledAgentIsGoneImmediately() throws {
        let scratch = try folder("killed")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let identity = VolumeIdentity(uuid: "Studio")
        let file = scratch.appending(path: "status.json")
        // A status file as fresh as it can be, naming a disk, left behind by
        // an agent that is no longer running. A heartbeat would believe this
        // for a minute and a half; the lock does not believe it at all.
        try AgentStatus(
            pid: 991,
            writtenAt: Date(),
            disks: [AgentStatus.DiskEntry(identity: identity)]
        ).write(to: file)

        let bridge = AgentBridge(
            statusFile: file, lockFile: scratch.appending(path: "agent.lock"), indexes: scratch
        )
        bridge.reload()
        #expect(!bridge.isAlive)
        #expect(!bridge.isKeeping(identity))
        #expect(bridge.entry(for: identity) == nil)
    }

    @Test("an agent that has never heard of this disk does not stop the app watching it")
    func anUnknownDiskIsStillTheAppsToWatch() throws {
        var fixture = try FixtureTree(name: "bridge-unknown")
        defer { fixture.remove() }
        try fixture.file("a/one.bin", bytes: 4096)
        let scratch = try folder("unknown")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let disk = mountedDisk(at: fixture.root, name: "Brand new")
        // Alive, and keeping a different disk current. This one has no index
        // yet, so the agent has nothing to keep — and if the app deferred
        // anyway, nobody would be watching it at all.
        let (bridge, claim) = try bridge(in: scratch, status: AgentStatus(
            pid: 991,
            writtenAt: Date(),
            disks: [AgentStatus.DiskEntry(identity: VolumeIdentity(uuid: "Somewhere else"))]
        ))
        // The claim is what makes an agent exist for this test, and it has to
        // outlive the assertions — a release build is free to let go of it at
        // its last use, which would end the agent halfway through.
        defer { withExtendedLifetime(claim) {} }
        let model = model(with: bridge)
        model.adopt([disk])
        model.setWatching(true, for: disk)

        #expect(bridge.isAlive)
        #expect(!model.isAgentKeeping(disk))
        #expect(disk.watcher != nil)
        model.stopFileUpdates(for: disk)
    }

    @Test("with the setting off the app watches its own disks whatever is running")
    func theSettingIsTheSwitch() throws {
        var fixture = try FixtureTree(name: "bridge-setting-off")
        defer { fixture.remove() }
        try fixture.file("a/one.bin", bytes: 4096)
        let scratch = try folder("setting-off")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let disk = mountedDisk(at: fixture.root, name: "Mine")
        let (bridge, claim) = try bridge(in: scratch, status: AgentStatus(
            pid: 991,
            writtenAt: Date(),
            disks: [AgentStatus.DiskEntry(identity: disk.identity)]
        ))
        // The claim is what makes an agent exist for this test, and it has to
        // outlive the assertions — a release build is free to let go of it at
        // its last use, which would end the agent halfway through.
        defer { withExtendedLifetime(claim) {} }
        let model = model(with: bridge, indexingWhileClosed: false)
        model.adopt([disk])
        model.setWatching(true, for: disk)

        #expect(!model.isAgentKeeping(disk))
        #expect(disk.watcher != nil)
        model.stopFileUpdates(for: disk)
    }

    // MARK: - What the card says

    @Test("a disk the agent keeps says so on its card")
    func theCardSaysWhoIsKeepingIt() throws {
        let scratch = try folder("card")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let disk = mountedDisk(at: scratch, name: "Studio")
        disk.filesUpdatedAt = Date().addingTimeInterval(-3600)

        let (bridge, claim) = try bridge(in: scratch, status: AgentStatus(
            pid: 991,
            writtenAt: Date(),
            disks: [AgentStatus.DiskEntry(
                identity: disk.identity, indexWrittenAt: Date().addingTimeInterval(-30)
            )],
        ))
        // The claim is what makes an agent exist for this test, and it has to
        // outlive the assertions — a release build is free to let go of it at
        // its last use, which would end the agent halfway through.
        defer { withExtendedLifetime(claim) {} }
        let model = model(with: bridge)
        model.adopt([disk])

        let line = try #require(model.filesFreshness(for: disk))
        #expect(line.contains("kept up to date in the background"))
        // The agent's stamp, not the app's hour-old one.
        #expect(!line.contains("hour"))

        disk.volume = volume("Studio", at: nil)
        #expect(!model.isAgentKeeping(disk))
        #expect(model.filesFreshness(for: disk)?.contains("kept up to date") != true)
    }

    @Test("and one nobody is keeping says exactly what it said before")
    func theCardIsUnchangedWithoutAnAgent() throws {
        let scratch = try folder("card-plain")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let disk = Disk(volume: volume("Studio", at: nil))
        disk.filesUpdatedAt = Date().addingTimeInterval(-3600)

        let (bridge, claim) = try bridge(in: scratch, status: nil, running: false)
        // The claim is what makes an agent exist for this test, and it has to
        // outlive the assertions — a release build is free to let go of it at
        // its last use, which would end the agent halfway through.
        defer { withExtendedLifetime(claim) {} }
        let model = model(with: bridge)
        model.adopt([disk])
        #expect(model.filesFreshness(for: disk) == disk.filesFreshness)
    }
}
