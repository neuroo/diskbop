//
//  AppLeftoverTests.swift
//  DiskBopCoreTests
//
//  An uninstaller that guesses is how somebody loses a photo library. What is
//  matched, and what is deliberately not, is the whole of this feature.
//

import Foundation
import Testing
@testable import DiskBopCore

@Suite("What an app leaves behind")
struct AppLeftoverTests {

    private let manager = FileManager.default

    private func library() throws -> URL {
        let root = manager.temporaryDirectory
            .appending(path: "diskbop-library-\(UUID().uuidString)", directoryHint: .isDirectory)
        for folder in [
            "Preferences", "Caches", "Saved Application State", "Containers",
            "Application Support", "Logs", "LaunchAgents", "Group Containers",
            "HTTPStorages", "WebKit",
        ] {
            try manager.createDirectory(
                at: root.appending(path: folder, directoryHint: .isDirectory),
                withIntermediateDirectories: true
            )
        }
        return root
    }

    private func write(_ relative: String, bytes: Int, in library: URL) throws {
        let url = library.appending(path: relative, directoryHint: .notDirectory)
        try manager.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data(repeating: 7, count: bytes).write(to: url)
    }

    @Test("everywhere macOS puts an app's own housekeeping")
    func findsTheUsualPlaces() throws {
        let library = try library()
        defer { try? manager.removeItem(at: library) }

        try write("Preferences/com.example.Thing.plist", bytes: 900, in: library)
        try write("Caches/com.example.Thing/blob.bin", bytes: 40_000, in: library)
        try write("Saved Application State/com.example.Thing.savedState/w.data", bytes: 10, in: library)
        try write("Containers/com.example.Thing/Data/file.txt", bytes: 200, in: library)
        try write("LaunchAgents/com.example.Thing.plist", bytes: 300, in: library)
        try write("HTTPStorages/com.example.Thing/cookies", bytes: 50, in: library)
        try write("Group Containers/AB12CD34.com.example.Thing/shared.db", bytes: 700, in: library)

        let found = AppLeftovers.of(bundleID: "com.example.Thing", in: library)
        let kinds = Set(found.map(\.kind))
        #expect(kinds == [
            .preferences, .caches, .savedState, .container,
            .launchAgent, .webStorage, .groupContainer,
        ])
        // Biggest first, and a folder is what is under it.
        #expect(found.first?.kind == .caches)
        #expect(found.first?.allocated ?? 0 >= 40_000)
    }

    /// The rule that keeps this safe. A folder in Application Support called
    /// `Photos` belongs to whoever wrote it.
    @Test("another app's folder is never matched on a name that merely looks alike")
    func neverMatchesByResemblance() throws {
        let library = try library()
        defer { try? manager.removeItem(at: library) }

        try write("Application Support/com.example.ThingExtra/data.bin", bytes: 900, in: library)
        try write("Preferences/com.example.Thing.Helper.plist", bytes: 100, in: library)
        try write("Caches/com.example.Thingy/blob", bytes: 100, in: library)
        try write("Group Containers/AB12.com.other.Thing/x", bytes: 100, in: library)

        #expect(AppLeftovers.of(bundleID: "com.example.Thing", in: library).isEmpty)
    }

    /// Two places macOS names by app rather than by identifier, and an exact
    /// match is the whole of what makes that safe.
    @Test("a folder named for the app is matched exactly or not at all")
    func nameMatchesAreExact() throws {
        let library = try library()
        defer { try? manager.removeItem(at: library) }

        try write("Application Support/Thing/settings.json", bytes: 500, in: library)
        try write("Application Support/Thing Pro/other.json", bytes: 500, in: library)

        let found = AppLeftovers.of(bundleID: "com.example.Thing", named: "Thing", in: library)
        #expect(found.count == 1)
        #expect(found.first?.name == "Thing")

        // And without a name to go on, neither is touched.
        #expect(AppLeftovers.of(bundleID: "com.example.Thing", in: library).isEmpty)
    }

    /// The warning that has to be right. Caches are the app's business;
    /// Application Support and containers are where documents, libraries and
    /// licences live.
    @Test("what might hold somebody's own work is marked as such")
    func personalDataIsFlagged() {
        #expect(AppLeftovers.Item.Kind.applicationSupport.mayHoldPersonalData)
        #expect(AppLeftovers.Item.Kind.container.mayHoldPersonalData)
        #expect(AppLeftovers.Item.Kind.groupContainer.mayHoldPersonalData)
        #expect(!AppLeftovers.Item.Kind.caches.mayHoldPersonalData)
        #expect(!AppLeftovers.Item.Kind.savedState.mayHoldPersonalData)
        #expect(!AppLeftovers.Item.Kind.preferences.mayHoldPersonalData)
    }

    /// Without an identifier there is nothing safe to match on.
    @Test("an app with no bundle identifier leaves nothing to find")
    func noIdentifierFindsNothing() throws {
        let library = try library()
        defer { try? manager.removeItem(at: library) }
        try write("Caches/Thing/blob", bytes: 100, in: library)

        #expect(AppLeftovers.of(bundleID: "", named: "Thing", in: library).isEmpty)
        #expect(AppLeftovers.of(bundleID: "Thing", named: "Thing", in: library).isEmpty)
    }

    @Test("an app that left nothing behind reports nothing")
    func cleanAppsReportNothing() throws {
        let library = try library()
        defer { try? manager.removeItem(at: library) }
        #expect(AppLeftovers.of(bundleID: "com.example.Nothing", in: library).isEmpty)
    }
}
