//
//  StoredStateTests.swift
//  DiskBopKitTests
//

import Foundation
import Testing
@testable import DiskBopCore
@testable import DiskBopKit

@MainActor
@Suite("Forgetting a disk")
struct StoredStateTests {

    /// Two places forget a disk and both used to name the files themselves,
    /// so both had missed the same one: what Spotlight said about somebody's
    /// photos stayed in the container after they asked DiskBop to forget the
    /// disk it came from.
    @Test("forgetting a disk takes its media table with it")
    func forgettingRemovesEverything() throws {
        let identity = VolumeIdentity(uuid: "stored-state-test")
        let index = try #require(AppSupport.indexFile(for: identity.rawValue))
        let media = try #require(AppSupport.mediaFile(for: identity.rawValue))
        defer { StoredState.forget(identity) }

        try Data(count: 32).write(to: index)
        try Data(count: 32).write(to: media)
        var capacity = CapacityLog()
        _ = capacity.append(CapacityPoint(
            readAt: Date(), available: 1_000, total: 2_000
        ))
        HistoryStore.save(capacity, for: identity)
        #expect(!HistoryStore.loadCapacityLog(for: identity).isEmpty)

        let manager = FileManager.default
        #expect(manager.fileExists(atPath: index.path(percentEncoded: false)))
        #expect(manager.fileExists(atPath: media.path(percentEncoded: false)))

        StoredState.forget(identity)

        #expect(!manager.fileExists(atPath: index.path(percentEncoded: false)))
        #expect(!manager.fileExists(atPath: media.path(percentEncoded: false)))
        // Asked for by its content: `HistoryStore.directory(for:)` makes the
        // folder when it is asked where it is, so testing for the folder would
        // have created the thing it was checking had gone.
        #expect(HistoryStore.loadCapacityLog(for: identity).isEmpty)
    }

    /// The one thing forgetting must not remove: the note that says a copy to
    /// this disk was interrupted, and which folder its half-written files are
    /// in. Without it nothing knows to sweep them.
    @Test("an interrupted copy is still swept after the disk is forgotten")
    func theJournalSurvives() throws {
        let identity = VolumeIdentity(uuid: "stored-state-journal")
        let note = try #require(AppSupport.operationFile(for: identity.rawValue, creating: true))
        defer { try? FileManager.default.removeItem(at: note) }

        try Data("{}".utf8).write(to: note)
        StoredState.forget(identity)
        #expect(FileManager.default.fileExists(atPath: note.path(percentEncoded: false)))
        #expect(!StoredState.files(for: identity).contains(note))
    }
}
