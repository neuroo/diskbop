//
//  AgentStatusTests.swift
//  DiskBopCoreTests
//
//  What the app is allowed to conclude from the file the background agent
//  leaves behind. Getting this wrong in either direction is expensive: believe
//  a dead agent and nothing keeps the indexes current, disbelieve a live one
//  and two processes walk the same tree.
//

import Foundation
import Testing
@testable import DiskBopCore

@Suite("Agent status")
struct AgentStatusTests {

    private func scratch(_ name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "diskbop-agent-\(name)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func status(
        writtenAt: Date = Date(),
        pid: Int32 = 4242,
        disks: [AgentStatus.DiskEntry] = []
    ) -> AgentStatus {
        AgentStatus(pid: pid, writtenAt: writtenAt, disks: disks)
    }

    @Test("a status file round-trips through the disk unchanged")
    func roundTrips() throws {
        let folder = try scratch("round-trip")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "status.json")

        let written = status(
            writtenAt: Date(timeIntervalSince1970: 1_780_000_000),
            disks: [
                AgentStatus.DiskEntry(
                    identity: VolumeIdentity(uuid: "studio"),
                    indexWrittenAt: Date(timeIntervalSince1970: 1_779_999_000),
                    entryCount: 412_003,
                    capacity: CapacityReading(
                        total: 2_000_000_000,
                        available: 684_000_000,
                        purgeable: nil,
                        metric: .available,
                        readAt: Date(timeIntervalSince1970: 1_779_999_500)
                    )
                ),
            ]
        )
        try written.write(to: file)

        let read = try #require(AgentStatus.read(from: file))
        #expect(read == written)
        #expect(read.entry(for: VolumeIdentity(uuid: "studio"))?.entryCount == 412_003)
        #expect(read.entry(for: VolumeIdentity(uuid: "elsewhere")) == nil)
    }

    @Test("Precise index times round-trip and existing version 2 status files still load")
    func indexPrecision() throws {
        let folder = try scratch("precision")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "status.json")
        let identity = VolumeIdentity(uuid: "studio")
        let time = Date(timeIntervalSinceReferenceDate: 800_000_000.1234567)
        try status(disks: [.init(identity: identity, indexWrittenAt: time)]).write(to: file)
        #expect(AgentStatus.read(from: file)?.entry(for: identity)?.indexWrittenAt == time)

        let original = try Data(contentsOf: file)
        var object = try #require(JSONSerialization.jsonObject(with: original) as? [String: Any])
        var disks = try #require(object["disks"] as? [[String: Any]])
        #expect(disks[0]["indexWrittenAt"] is String)
        disks[0].removeValue(forKey: "indexReferenceSeconds")
        object["disks"] = disks
        try JSONSerialization.data(withJSONObject: object).write(to: file)
        let legacy = try #require(AgentStatus.read(from: file)?.entry(for: identity))
        #expect(legacy.indexWrittenAt == Date(timeIntervalSinceReferenceDate: 800_000_000))
    }

    @Test("a missing status file is an absent agent, not a failure")
    func missingFileIsAbsence() throws {
        let folder = try scratch("missing")
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(AgentStatus.read(from: folder.appending(path: "status.json")) == nil)
    }

    @Test("so is an unreadable one")
    func unreadableFileIsAbsence() throws {
        let folder = try scratch("unreadable")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "status.json")
        try Data("{ not json at all".utf8).write(to: file)
        #expect(AgentStatus.read(from: file) == nil)
    }

    @Test("and so is one written to a schema this version does not know")
    func futureSchemaIsAbsence() throws {
        let folder = try scratch("schema")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "status.json")
        var written = status()
        written.version = AgentStatus.schemaVersion + 1
        try written.write(to: file)
        // Discarded rather than reinterpreted. The app then does the work
        // itself, which is the safe way round to be wrong.
        #expect(AgentStatus.read(from: file) == nil)
    }

    // MARK: - Liveness

    @Test("an unheld lock file is no agent, and a held one is")
    func theLockIsTheAnswer() throws {
        let folder = try scratch("lock")
        defer { try? FileManager.default.removeItem(at: folder) }
        let lock = folder.appending(path: "agent.lock")

        // Nothing has ever run here, and asking must not create the file.
        #expect(!AgentLock.isHeld(at: lock))
        #expect(!FileManager.default.fileExists(atPath: lock.path(percentEncoded: false)))

        var claim: AgentLock.Claim? = AgentLock.Claim(at: lock)
        #expect(claim != nil)
        // `flock` is per open file description, so this is a true answer even
        // though the claim above is held by this same process.
        #expect(AgentLock.isHeld(at: lock))

        // A second agent is refused while the first holds it.
        #expect(AgentLock.Claim(at: lock) == nil)

        claim = nil
        // The kernel drops the lock with the claim, which is the whole point:
        // an agent that is killed stops looking alive immediately, where a
        // heartbeat would have gone on claiming it for another ninety seconds.
        #expect(!AgentLock.isHeld(at: lock))

        // And the file is deliberately left behind. It is not the signal.
        #expect(FileManager.default.fileExists(atPath: lock.path(percentEncoded: false)))
    }

    @Test("a status file left behind by a stopped agent says nothing about liveness")
    func aStatusFileIsNotALivenessClaim() throws {
        let folder = try scratch("outlived")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "status.json")
        try status(writtenAt: Date()).write(to: file)

        // Freshly written, and there is still no agent — because nothing here
        // holds the lock. This is the case a heartbeat gets wrong.
        #expect(AgentStatus.read(from: file) != nil)
        #expect(!AgentLock.isHeld(at: folder.appending(path: "agent.lock")))
    }
}
