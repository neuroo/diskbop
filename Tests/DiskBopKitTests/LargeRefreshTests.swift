//
//  LargeRefreshTests.swift
//  DiskBopKitTests
//

import AppKit
import DiskBopFixtures
import SwiftUI
import Testing
@testable import DiskBopCore
@testable import DiskBopKit

/// Opt in with DISKBOP_MEMORY=1 and run alone in a release build. All paths
/// below are synthetic except for one real changing directory in a fixture.
/// Set DISKBOP_MEMORY_UPDATES for a longer run (24 to 600 changes).
@Suite("Large live index", .serialized)
@MainActor
struct LargeRefreshTests {
    nonisolated static let enabled = ProcessInfo.processInfo.environment["DISKBOP_MEMORY"] == "1"

    @Test("Switch tabs while files arrive in a five-million-entry index", .enabled(if: Self.enabled))
    func refreshWhileBrowsing() async throws {
        ModelFixtures.useScratchHome()
        var fixture = try FixtureTree(name: "large-live")
        defer { fixture.remove() }
        let folder = fixture.root.appending(path: "dir-0/dir-0-0")
        try fixture.file("dir-0/dir-0-0/first.dat", bytes: 128)
        let model = AppModel(settings: .temporary())
        model.settings.maximumEntries = 10_000_000
        model.settings.keepsHistory = false
        let disk = ModelFixtures.mountedDisk(at: fixture.root, name: "Large-\(UUID())")
        let indexURL = try #require(AppSupport.indexFile(for: disk.identity.rawValue))
        defer { try? FileManager.default.removeItem(at: indexURL) }
        let start = AppFootprintTests.footprint()
        let previousPeak = AppFootprintTests.footprint(peak: true)
        try #require(start > 0)
        let device = try DirectoryScanner.scan(root: fixture.root).get().inventory.deviceID
        disk.inventory = StartupTests.tree(entries: 5_000_000, root: fixture.root, deviceID: device)
        disk.childIndex = disk.inventory.map(ChildIndex.init)
        // Longer runs should exercise the real one-minute save window.
        disk.indexSavedAt = Date()
        ModelFixtures.showing(disk, in: model)
        defer { model.stopFileUpdates(for: disk) }
        let files = FilesView(model: model, disk: disk).frame(width: 1280, height: 820)
        let hosting = NSHostingView(rootView: files)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1280, height: 820),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        defer { window.contentView = nil }
        let size = AppFootprintTests.columnBytes(of: disk.inventory)
        let tabs: [AppModel.DiskTab] = [.space, .map, .files, .strata, .tools]
        var high: Int64 = 0
        let requested = ProcessInfo.processInfo.environment["DISKBOP_MEMORY_UPDATES"].flatMap { Int($0) }
        let updates = min(600, max(24, requested ?? 24))
        for step in 0..<updates {
            model.tab = tabs[(step / 3) % tabs.count]
            try fixture.file("dir-0/dir-0-0/arrival-\(step).dat", bytes: 1024)
            model.pendingChanges[disk.identity] = [folder.path(percentEncoded: false)]
            await model.applyPendingChanges(for: disk.identity)
            window.layoutIfNeeded()
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(130))
            let used = AppFootprintTests.footprint() - start
            high = max(high, used)
            print("  Update \(step + 1) \(model.tab) \(used >> 20) MiB, columns \(size >> 20) MiB")
            // Stop the test itself long before it can create memory pressure.
            try #require(used < 6 * size + 256 * 1_048_576)
        }
        let index = try #require(disk.inventory)
        let active = try #require(disk.childIndex?.node(for: folder.path(percentEncoded: false), in: index))
        #expect(index.descendants[Int(active)] == updates + 1)
        let peak = AppFootprintTests.footprint(peak: true)
        let limit = 5 * size + 256 * 1_048_576
        print("  Baseline \(start >> 20) MiB, kernel peak \(peak >> 20) MiB, sampled rise \(high >> 20) MiB")
        print("  Index saved during run: \(disk.lastSavedRevision != nil)")
        #expect(peak > 0)
        #expect(peak <= max(previousPeak, start + limit))
        #expect(high < limit)
    }
}
