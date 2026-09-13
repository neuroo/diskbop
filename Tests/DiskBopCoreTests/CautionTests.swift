//
//  CautionTests.swift
//  DiskBopCoreTests
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore

@Suite("Cautions")
struct CautionTests {

    /// A scanned tree, and the fixture to take away afterwards.
    private func tree(
        _ name: String,
        _ build: (inout FixtureTree) throws -> Void
    ) throws -> (inventory: Inventory, fixture: FixtureTree) {
        var fixture = try FixtureTree(name: name)
        try build(&fixture)
        return (try DirectoryScanner.scan(root: fixture.root).get().inventory, fixture)
    }

    private func node(_ path: String, in inventory: Inventory) throws -> Int {
        let children = ChildIndex(inventory)
        let full = inventory.root.appending(path: path, directoryHint: .notDirectory)
        let found = children.node(for: full.path(percentEncoded: false), in: inventory)
        return Int(try #require(found, "no node for \(path)"))
    }

    /// A folder's row shows one size and hides a thousand decisions. This is
    /// the one thing that has to be said before a folder moves.
    @Test("a folder says what goes with it")
    func folderSaysWhatItTakes() throws {
        let (inventory, fixture) = try tree("cautions") { fixture in
            for index in 0..<5 { try fixture.file("Papers/paper-\(index).pdf", bytes: 4_096) }
        }
        defer { fixture.remove() }

        let cautions = Cautions.about(try node("Papers", in: inventory), in: inventory)
        let said = cautions.map(\.text).joined(separator: " ")
        #expect(said.contains("5 items"))
        #expect(cautions.contains { $0.weight == .warning })
    }

    @Test("an empty folder says so rather than warning about nothing")
    func emptyFolderIsJustAFact() throws {
        var fixture = try FixtureTree(name: "cautions-empty")
        defer { fixture.remove() }
        try fixture.file("Keep/a.bin", bytes: 16)
        try FileManager.default.createDirectory(
            at: fixture.root.appending(path: "Nothing"), withIntermediateDirectories: true
        )
        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory

        let cautions = Cautions.about(try node("Nothing", in: inventory), in: inventory)
        #expect(cautions.allSatisfy { $0.weight == .note })
        #expect(cautions.contains { $0.text.contains("empty") })
    }

    /// Moving an app to the Trash is how a Mac uninstalls one, and nothing on
    /// the row says that.
    @Test("an app says that moving it uninstalls it")
    func appSaysItUninstalls() throws {
        let (inventory, fixture) = try tree("cautions") { fixture in
            try fixture.file("Thing.app/Contents/MacOS/Thing", bytes: 40_960)
        }
        defer { fixture.remove() }

        let cautions = Cautions.about(try node("Thing.app", in: inventory), in: inventory)
        #expect(cautions.contains { $0.text.lowercased().contains("uninstall") })
        #expect(cautions.contains { $0.weight == .warning })
    }

    @Test("a photo library says to check for another copy first")
    func libraryAsksForAnotherCopy() throws {
        let (inventory, fixture) = try tree("cautions") { fixture in
            try fixture.file("Pictures.photoslibrary/database/x.db", bytes: 8_192)
        }
        defer { fixture.remove() }

        let said = Cautions.about(try node("Pictures.photoslibrary", in: inventory), in: inventory)
            .map(\.text).joined(separator: " ")
        #expect(said.contains("another copy"))
    }

    /// Paths are read off a string rather than a live filesystem, so they can
    /// be checked for every shape at once.
    @Test("where a thing lives says who put it there")
    func placeIsRecognised() throws {
        let library = try #require(Cautions.whereItLives("/Users/someone/Library/Containers/x"))
        #expect(library.weight == .warning)
        #expect(library.text.contains("Library"))

        let apps = try #require(Cautions.whereItLives("/Applications/Thing.app"))
        #expect(apps.weight == .warning)

        let system = try #require(Cautions.whereItLives("/System/Library/Fonts/x.ttf"))
        #expect(system.text.contains("macOS"))

        // Somebody's own files get nothing said about them: there is nothing
        // this app knows about them that they do not know better.
        #expect(Cautions.whereItLives("/Users/someone/Documents/tax-2019.pdf") == nil)
        #expect(Cautions.whereItLives("/Volumes/Archive/Wedding/DSC_0001.jpg") == nil)
        #expect(Cautions.whereItLives("") == nil)
    }

    /// A cloud placeholder's size is real and its storage is not, so the
    /// number beside it is not space that comes back.
    @Test("an iCloud-only file says moving it frees nothing")
    func cloudOnlyFreesNothing() throws {
        let storage = InventoryStorage()
        storage.appendRoot(name: "Root")
        var batch = DirectoryBatch(
            node: 0, insidePackage: false, handle: nil, nameBytes: [], entries: [], errorCode: 0
        )
        let name = "faraway.mov"
        batch.nameBytes.append(contentsOf: name.utf8)
        batch.entries.append(ScannedEntry(
            nameOffset: 0,
            nameLength: UInt16(name.utf8.count),
            flags: Inventory.Flags.dataless.rawValue,
            kind: FileKindTable.kind(forName: name).rawValue,
            fileID: 2,
            logicalSize: 4_000_000_000,
            allocatedSize: 0,
            modified: 0
        ))
        _ = storage.append(batch)
        let inventory = storage.finish(root: URL(filePath: "/root"), deviceID: 1)

        let said = Cautions.about(1, in: inventory).map(\.text).joined(separator: " ")
        #expect(said.contains("iCloud"))
        #expect(said.contains("frees nothing"))
    }

    @Test("a node that is not there says nothing rather than crashing")
    func outOfRangeIsSilent() throws {
        let (inventory, fixture) = try tree("cautions") { fixture in
            try fixture.file("a.bin", bytes: 16)
        }
        defer { fixture.remove() }
        #expect(Cautions.about(-1, in: inventory).isEmpty)
        #expect(Cautions.about(inventory.count, in: inventory).isEmpty)
        #expect(Cautions.about(999_999, in: inventory).isEmpty)
    }
}
