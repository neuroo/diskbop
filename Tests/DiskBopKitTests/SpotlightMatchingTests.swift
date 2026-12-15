//
//  SpotlightMatchingTests.swift
//  DiskBopKitTests
//
//  Spotlight deals in paths and the index deals in file ids, so the two are
//  matched exactly once — here. Everything downstream is by file id, which is
//  why getting this wrong would put one photo's date taken on another photo.
//
//  Nothing here runs a query: the records are the shape `NSMetadataQuery`
//  hands back, made up, so the matching can be tested without a Spotlight
//  index and without a Mac that has one.
//

import Foundation
import Testing
@testable import DiskBopCore
@testable import DiskBopKit
import DiskBopFixtures

@MainActor
@Suite("Matching Spotlight's answers to the index")
struct SpotlightMatchingTests {

    private func record(
        _ path: String,
        taken: Date? = nil,
        opened: Date? = nil,
        camera: String? = "iPhone 12",
        screenCapture: Bool = false
    ) -> SpotlightGatherer.Record {
        SpotlightGatherer.Record(
            path: path,
            taken: taken,
            lastOpened: opened,
            width: 4_032,
            height: 3_024,
            duration: 0,
            camera: camera,
            codec: nil,
            isScreenCapture: screenCapture
        )
    }

    /// Two photos with the same name in different folders, which is the case
    /// that tells matching by path apart from matching by name.
    private struct Tree {
        var fixture: FixtureTree
        let inventory: Inventory
        let children: ChildIndex

        init() throws {
            var fixture = try FixtureTree(name: "spotlight")
            try fixture.file("Trip/IMG_0001.HEIC", bytes: 4_000)
            try fixture.file("Trip/IMG_0002.HEIC", bytes: 4_000)
            try fixture.file("Other/IMG_0001.HEIC", bytes: 4_000)
            self.fixture = fixture
            inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
            children = ChildIndex(inventory)
        }

        func path(_ relative: String) -> String {
            fixture.root.appending(path: relative).path(percentEncoded: false)
        }
    }

    @Test("An indexed media pass skips packages, non-media, cloud files and current rows")
    func indexedPass() throws {
        var fixture = try FixtureTree(name: "indexed-media")
        defer { fixture.remove() }
        try fixture.file("Photos/one.jpg", bytes: 42)
        try fixture.file("Photos/two.jpg", bytes: 42)
        try fixture.file("Photos/download.png", bytes: 22)
        try fixture.file("Notes.txt", bytes: 42)
        try fixture.file("App.app/icon.png", bytes: 10)
        var index = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let paths = ChildIndex(index)
        let at = try #require(paths.node(for: index.rootPath + "/Photos/download.png", in: index))
        index.flags[Int(at)] |= Inventory.Flags.dataless.rawValue
        let token = ScanToken()
        var reads = 0
        let progress: @Sendable (Int) -> Void = { _ in }
        let blank = MediaTable()
        let result = IndexedMedia.collect(in: index, table: blank, token: token, progress: progress) {
            reads += 1
            return record($0)
        }
        let table = try #require(result)
        #expect(table.count == 2 && reads == 2)
        let second = IndexedMedia.collect(in: index, table: table, token: token, progress: progress) {
            reads += 1
            return record($0)
        }
        #expect(second == nil && reads == 2)
        let stopped = IndexedMedia.collect(in: index, table: blank, token: token, progress: progress) {
            reads += 1
            token.cancel()
            return record($0)
        }
        #expect(stopped == nil && reads == 3)
    }

    @Test("What Spotlight says about a path lands on that path's file, and no other")
    func matchesByPath() throws {
        let tree = try Tree()
        defer { tree.fixture.remove() }
        let inventory = tree.inventory
        let children = tree.children

        let taken = Date(timeIntervalSince1970: 1_565_000_000)
        var table = MediaTable()
        table.absorb(
            [record(tree.path("Trip/IMG_0001.HEIC"), taken: taken)],
            matching: inventory,
            children: children
        )

        // The one it was about.
        let trip = try #require((1..<inventory.count).first {
            inventory.path(of: $0).hasSuffix("Trip/IMG_0001.HEIC")
        })
        let entry = try #require(table[inventory.fileID[trip]])
        #expect(entry.takenDate?.timeIntervalSince1970 == taken.timeIntervalSince1970)
        #expect(entry.source.contains(.spotlight))
        #expect(entry.width == 4_032)

        // And the file with the same name in another folder is untouched:
        // matching on names rather than paths would have put one photo's date
        // on another's.
        let other = try #require((1..<inventory.count).first {
            inventory.path(of: $0).hasSuffix("Other/IMG_0001.HEIC")
        })
        #expect(table[inventory.fileID[other]] == nil)
        #expect(table.count == 1)
    }

    @Test("A record for something outside the index is dropped, not guessed at")
    func ignoresStrangers() throws {
        let tree = try Tree()
        defer { tree.fixture.remove() }
        let inventory = tree.inventory
        let children = tree.children

        var table = MediaTable()
        table.absorb(
            [
                record("/Users/somebody/Pictures/IMG_0001.HEIC"),
                record(tree.path("Trip/gone.HEIC")),
            ],
            matching: inventory,
            children: children
        )
        #expect(table.isEmpty)
        // It still counts as having asked, so the tab stops saying "asking".
        #expect(table.gatheredAt != nil)
    }

    @Test("A row is stamped with the file's date changed, so a re-save invalidates it")
    func stampsForInvalidation() throws {
        let tree = try Tree()
        defer { tree.fixture.remove() }
        let inventory = tree.inventory
        let children = tree.children

        var table = MediaTable()
        let path = tree.path("Trip/IMG_0002.HEIC")
        table.absorb([record(path, taken: Date())], matching: inventory, children: children)

        let node = try #require(children.node(for: path, in: inventory))
        let id = inventory.fileID[Int(node)]
        #expect(table.isCurrent(id, modified: inventory.modified[Int(node)]))
        #expect(!table.isCurrent(id, modified: inventory.modified[Int(node)] + 1))
        #expect(table.stale(against: inventory).contains { $0 != id })
    }

    @Test("Spotlight's screen-capture mark travels with the row")
    func carriesTheMark() throws {
        let tree = try Tree()
        defer { tree.fixture.remove() }
        let inventory = tree.inventory
        let children = tree.children

        var table = MediaTable()
        let path = tree.path("Trip/IMG_0001.HEIC")
        table.absorb(
            [record(path, camera: nil, screenCapture: true)],
            matching: inventory,
            children: children
        )
        let node = try #require(children.node(for: path, in: inventory))
        let entry = try #require(table[inventory.fileID[Int(node)]])
        #expect(entry.isScreenCapture)
        // No camera means no camera, not an empty string in the string table.
        #expect(entry.camera == -1)
        #expect(table.string(entry.camera) == nil)
    }

    @Test("A file with no open record keeps none, rather than being given today")
    func noOpenRecord() throws {
        let tree = try Tree()
        defer { tree.fixture.remove() }
        let inventory = tree.inventory
        let children = tree.children

        var table = MediaTable()
        let path = tree.path("Trip/IMG_0001.HEIC")
        table.absorb([record(path, taken: Date())], matching: inventory, children: children)

        let node = try #require(children.node(for: path, in: inventory))
        let entry = try #require(table[inventory.fileID[Int(node)]])
        #expect(!entry.hasOpenRecord)
        #expect(entry.lastOpenedDate == nil)
    }
}
