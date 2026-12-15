//
//  LibrarySearchTests.swift
//  DiskBopKitTests
//

import Foundation
import Testing
@testable import DiskBopCore
@testable import DiskBopKit

@MainActor
@Suite("Searching the disk library")
struct LibrarySearchTests {
    private let app = AppModel(settings: .temporary())

    init() { ModelFixtures.useScratchHome() }

    private func sample(_ name: String, mounted: Bool = false, encrypted: Bool = false) -> Disk {
        let root = URL(filePath: "/Volumes/\(name)")
        let disk = Disk(volume: ModelFixtures.volume(name, at: mounted ? root : nil, encrypted: encrypted))
        disk.accessURL = mounted ? root : nil
        let files: [SampleDisks.Item] = [
            .folder("Visible", [
                .file("Photo-large.png", 91_001, daysAgo: 12),
                .file("Photo-small.png", 600, daysAgo: 9),
            ]),
            .init(
                name: ".private",
                flags: [.hidden, .directory],
                children: [.file("Photo-hidden.png", 500_000, daysAgo: 20)]
            ),
        ]
        disk.inventory = SampleDisks.inventory(named: name, items: files, root: root)
        return disk
    }

    @Test("The current scope, hidden setting, size floor and updated inventory invalidate old hits")
    func options() async {
        let offline = sample("Offline")
        let live = sample("Live", mounted: true)
        let locked = sample("Locked", encrypted: true)
        app.adopt([offline, live, locked])
        app.settings.minimumVisibleBytes = 1_000
        app.settings.showsHiddenFiles = false
        let onlySaved = LibrarySearch(" PHOTO ", includingConnected: false, model: app)
        let saved = await onlySaved.run()
        #expect(saved.map(\.name) == ["Photo-large.png"])
        #expect(saved.map(\.canReveal) == [false])
        let combined = LibrarySearch("photo", includingConnected: true, model: app)
        let names = await combined.run()
        #expect(names.count == 2)
        #expect(names.filter(\.canReveal).map(\.identity) == [live.identity])
        app.settings.showsHiddenFiles = true
        let all = LibrarySearch("photo", includingConnected: true, model: app)
        #expect(combined != all)
        let hits = await all.run()
        #expect(hits.count == 4)
        #expect(hits.first?.name == "Photo-hidden.png")
        live.inventory = nil
        #expect(all != LibrarySearch("photo", includingConnected: true, model: app))
        let short = LibrarySearch(" p ", includingConnected: true, model: app)
        #expect(short.sources.isEmpty)
    }

    @Test("Labels respect hidden directories and skip unavailable items")
    func labels() async throws {
        let offline = sample("Offline")
        let index = try #require(offline.inventory)
        let key = LibrarySummary.Key(index: index.revision, media: nil, hidden: false)
        let values = await LibrarySummary.read(index, children: nil, table: .init(), key: key)
        #expect(values.folders.map(\.name) == ["Visible"])
        let all = LibrarySummary.largest(index, children: nil, includeHidden: true)
        #expect(all.map(\.name) == [".private", "Visible"])
    }
}
