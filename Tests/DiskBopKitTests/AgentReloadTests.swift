//
//  AgentReloadTests.swift
//  DiskBopKitTests
//

import Foundation
import Testing
import DiskBopCore
import DiskBopFixtures
@testable import DiskBopKit

@MainActor
@Suite("Background index reloads", .serialized)
struct AgentReloadTests {
    init() { ModelFixtures.useScratchHome() }

    /// The folder, status, lock and index use the same layout as the agent.
    /// A callback between reading and returning can reproduce a race without sleeps.
    @MainActor
    private final class Session {
        let disk: Disk
        let model: AppModel
        let first = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let folder: URL
        let lock: AgentLock.Claim
        var reads = 0
        var duringRead: (() throws -> Void)?
        private var tree: FixtureTree

        init() throws {
            var tree = try FixtureTree(name: "agent-reload")
            let root = try tree.directory("disk")
            let indexes = try tree.directory("indexes")
            folder = indexes
            self.tree = tree
            disk = ModelFixtures.mountedDisk(at: root, name: "Library")
            lock = try #require(AgentLock.Claim(at: indexes.appending(path: "agent.lock")))
            let settings = Settings.temporary()
            settings.keepsIndexingWhileClosed = true
            let reader = Reader()
            let bridge = AgentBridge(
                statusFile: indexes.appending(path: "status.json"),
                lockFile: indexes.appending(path: "agent.lock"),
                indexes: indexes,
                readIndex: reader.read
            )
            model = AppModel(settings: settings, agent: bridge)
            reader.session = self
            model.adopt([disk])
        }

        @MainActor
        private final class Reader {
            weak var session: Session?

            func read(_ file: URL) async -> Inventory? {
                guard let session else { return nil }
                session.reads += 1
                let inventory = await ScanService.loadIndex(from: file)
                let callback = session.duringRead
                session.duringRead = nil
                do { try callback?() } catch { Issue.record(error) }
                return inventory
            }
        }

        func write(_ version: Int, at date: Date? = nil) throws {
            try tree.file("disk/document-\(version)", bytes: 128)
            let root = try #require(disk.accessURL)
            let inventory = try DirectoryScanner.scan(root: root).get().inventory
            let url = folder.appending(path: AppSupport.indexFileName(for: disk.identity.rawValue))
            try InventorySnapshot.write(inventory, to: url)
            let time = date ?? first.addingTimeInterval(TimeInterval(version))
            try AgentStatus(
                pid: 991,
                writtenAt: time,
                disks: [.init(identity: disk.identity, indexWrittenAt: time, entryCount: inventory.count)]
            ).write(to: folder.appending(path: "status.json"))
        }

        func finish() {
            model.stop()
            duringRead = nil
            tree.remove()
        }
    }

    @Test("A burst before and during the same read loads one copy")
    func coalescesNotifications() async throws {
        let session = try Session()
        defer { session.finish() }
        try session.write(0)
        let model = session.model
        for _ in 0..<32 { model.agentChanged() }
        let task = try #require(model.agentReload.task)
        session.duringRead = {
            for _ in 0..<32 { model.agentChanged() }
            #expect(model.agentReload.task == task)
        }
        await task.value
        #expect(session.reads == 1)
        let inventory = try #require(session.disk.inventory)
        #expect(inventory.count == 2)
        #expect(session.disk.childIndex?.accounts(for: inventory) == true)
        model.agentChanged()
        #expect(model.agentReload.task == nil)
        #expect(!model.agentReload.isPending)
    }

    @Test("A newer write during a read replaces the stale result")
    func catchesUp() async throws {
        let session = try Session()
        defer { session.finish() }
        try session.write(0)
        session.duringRead = {
            try session.write(1)
            session.model.agentChanged()
            session.duringRead = { #expect(session.disk.inventory == nil) }
        }
        session.model.agentChanged()
        await session.model.agentReload.task?.value
        #expect(session.reads == 2)
        #expect(session.disk.inventory?.count == 3)
        #expect(session.disk.filesUpdatedAt == session.first.addingTimeInterval(1))
        #expect(session.model.agentReload.task == nil)
    }

    @Test("Two writes in the same second publish the latest file list")
    func sameSecond() async throws {
        let session = try Session()
        defer { session.finish() }
        try session.write(0)
        session.model.agentChanged()
        await session.model.agentReload.task?.value
        let next = session.first.addingTimeInterval(0.125)
        try session.write(1, at: next)
        session.model.agentChanged()
        await session.model.agentReload.task?.value
        #expect(session.reads == 2)
        #expect(session.disk.filesUpdatedAt == next)
        #expect(session.disk.inventory?.count == 3)
    }

    @Test("Memory pressure defers a burst and resumes only the latest copy")
    func waitsForMemory() async throws {
        let session = try Session()
        defer { session.finish() }
        let model = session.model
        model.memoryPressureChanged(.warning)
        for version in 0..<3 {
            try session.write(version)
            model.agentChanged()
        }
        #expect(model.agentReload.task == nil)
        #expect(session.reads == 0)
        model.memoryPressureChanged(.normal)
        await model.agentReload.task?.value
        #expect(session.reads == 1)
        #expect(session.disk.inventory?.count == 4)
        #expect(!session.disk.waitingForMemory)
    }

    @Test("A pressure warning in flight releases the old read before resuming")
    func interruptionDuringRead() async throws {
        let session = try Session()
        defer { session.finish() }
        let model = session.model
        try session.write(0)
        session.duringRead = {
            model.memoryPressureChanged(.critical)
            try session.write(1)
            model.agentChanged()
            let first = model.agentReload.task
            model.memoryPressureChanged(.normal)
            #expect(first == model.agentReload.task)
            session.duringRead = { #expect(session.disk.inventory == nil) }
        }
        model.agentChanged()
        await model.agentReload.task?.value
        await model.agentReload.task?.value
        #expect(session.reads == 2)
        #expect(session.disk.inventory?.count == 3)
        #expect(!model.agentReload.isPending)
    }

    @Test("Stopping the bridge prevents late results and cancels deferred reads")
    func stopping() async throws {
        let session = try Session()
        defer { session.finish() }
        let model = session.model
        try session.write(0)
        session.duringRead = {
            model.memoryPressureChanged(.warning)
            model.stopAgentBridge()
        }
        model.agentChanged()
        await model.agentReload.task?.value
        model.memoryPressureChanged(.normal)
        #expect(model.agentReload.task == nil)
        #expect(!model.agentReload.isPending)
        #expect(session.reads == 1)
        #expect(session.disk.inventory == nil)
    }

    @Test("Discard reads after a pause, scope change, ejection, removal or manual scan",
          arguments: ["pause", "permission", "eject", "disconnect", "remove", "scan"])
    func invalidatedWhileReading(_ change: String) async throws {
        let session = try Session()
        defer { session.finish() }
        let disk = session.disk
        let model = session.model
        try session.write(0)
        session.duringRead = {
            switch change {
            case "pause": disk.arePausedFileUpdates = true
            case "permission": disk.scopeID = UUID()
            case "eject": disk.isEjecting = true
            case "disconnect": disk.volume = ModelFixtures.volume("Library", at: nil)
            case "remove": model.adopt([])
            default: disk.scanToken = ScanToken()
            }
        }
        model.agentChanged()
        await model.agentReload.task?.value
        #expect(session.reads == 1)
        #expect(disk.inventory == nil)
        #expect(disk.agentIndexDate == nil)
        #expect(disk.filesUpdatedAt == nil)
    }

    @Test("A startup index at least as new as the agent avoids disk I/O")
    func skipsRestoredIndex() async throws {
        let session = try Session()
        defer { session.finish() }
        try session.write(0)
        let disk = session.disk
        let root = try #require(disk.accessURL)
        disk.inventory = try DirectoryScanner.scan(root: root).get().inventory
        disk.loadedAt = session.first
        session.model.agentChanged()
        await session.model.agentReload.task?.value
        #expect(session.reads == 0)
        session.model.memoryPressureChanged(.warning)
        session.model.memoryPressureChanged(.normal)
        session.model.agentChanged()
        #expect(session.model.agentReload.task == nil)
        #expect(disk.agentIndexDate == session.first)
    }

    @Test("The agent takes over passive work but leaves a manual scan alone")
    func preservesManualScan() throws {
        let session = try Session()
        defer { session.finish() }
        try session.write(0)
        let disk = session.disk
        let token = ScanToken()
        disk.scanToken = token
        disk.phase = .reading(entries: 5, directory: "Library")
        session.model.agentChanged()
        #expect(disk.scanToken === token)
        #expect(!token.isCancelled)
        #expect(disk.phase != nil)
        #expect(session.model.agentReload.task == nil)
        disk.isPassiveScan = true
        session.model.agentChanged()
        #expect(token.isCancelled)
        #expect(disk.phase == nil)
        #expect(disk.scanToken == nil)
    }
}
