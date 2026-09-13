//
//  SettingsStoreTests.swift
//  DiskBopKitTests
//

import Foundation
import Testing
@testable import DiskBopKit

@MainActor
@Suite("A settings store for tests")
struct SettingsStoreTests {

    /// The bug this replaces: every `Settings.temporary()` made a real
    /// `UserDefaults` suite, and a suite is a file. Nothing removed them, so
    /// running the suite left one behind every time — 822 on the machine where
    /// this was found.
    @Test("a temporary store writes nothing into the preferences folder")
    func temporaryStoreTouchesNoFiles() throws {
        let folder = URL(filePath: NSHomeDirectory())
            .appending(path: "Library/Preferences", directoryHint: .isDirectory)
        func plists() -> Set<String> {
            let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
            return Set(names ?? [])
        }

        let before = plists()
        var settings: Settings? = Settings.temporary()
        settings?.confirmsBeforeTrash = false
        settings?.minimumVisibleBytes = 12_345
        settings?.showsHiddenFiles = true
        settings = nil

        // Synchronising is what would flush a real suite to disk, so if this
        // store were still file-backed it would be written by now.
        UserDefaults.standard.synchronize()
        #expect(!plists().subtracting(before).contains { $0.hasPrefix("diskbop.") })
    }

    @Test("two temporary stores cannot see each other")
    func storesAreIndependent() {
        let one = Settings.temporary()
        let two = Settings.temporary()
        one.minimumVisibleBytes = 777
        #expect(two.minimumVisibleBytes != 777)
    }

    /// Every default is the cautious one, and a store that answered `false`
    /// for a key nobody set would turn the Trash confirmation off on a fresh
    /// Mac. The registered values have to come back through each accessor.
    @Test("registered defaults come back through every accessor")
    func registeredDefaultsSurvive() {
        let settings = Settings.temporary()
        #expect(settings.confirmsBeforeTrash)
        #expect(!settings.showsHiddenFiles)
        #expect(settings.minimumVisibleBytes == 500 << 10)
        #expect(settings.capacityInterval == 300)
        #expect(settings.maximumEntries == 5_000_000)
        #expect(settings.keepsHistory)
        #expect(!settings.keepsIndexingWhileClosed)

        // And a value that was set wins over the one registered under it,
        // read back by a second Settings over the same store.
        let store = InMemoryDefaults()
        Settings(defaults: store).confirmsBeforeTrash = false
        #expect(!Settings(defaults: store).confirmsBeforeTrash)
    }
}
