//
//  ScannerTests.swift
//  DiskBopCoreTests
//

import Darwin
import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore

@Suite("Scanner")
struct ScannerTests {

    /// Every entry keyed by its path relative to the scanned root, which is
    /// what lets two engines be compared without depending on the order
    /// either of them happened to walk the tree.
    /// What both engines are supposed to decide identically.
    static let comparedFlags: [(Inventory.Flags, String)] = [
        (.directory, "directory-ness"),
        (.package, "package-ness"),
        (.insidePackage, "being inside a package"),
        (.symbolicLink, "being a symlink"),
        (.hidden, "hiddenness"),
        (.hardLinked, "having a second name"),
        (.duplicateLink, "being the second name"),
    ]

    static func entries(_ inventory: Inventory) -> [String: Entry] {
        var found: [String: Entry] = [:]
        for node in 1..<max(inventory.count, 1) {
            found[relativePath(inventory, node)] = Entry(
                logical: inventory.logicalSize[node],
                allocated: inventory.allocatedSize[node],
                modified: inventory.modified[node],
                flags: inventory.flags(of: node),
                kind: inventory.fileKind(of: node),
                fileID: inventory.fileID[node]
            )
        }
        return found
    }

    /// Built from the tree rather than from the URL, so the comparison cannot
    /// be thrown off by how the root happened to be spelled.
    static func relativePath(_ inventory: Inventory, _ node: Int) -> String {
        var components: [String] = []
        var current = node
        while current > 0 {
            components.append(inventory.name(of: current))
            current = Int(inventory.parent[current])
        }
        return "/" + components.reversed().joined(separator: "/")
    }

    struct Entry {
        var logical: Int64
        var allocated: Int64
        var modified: Int32
        var flags: Inventory.Flags
        var kind: FileKind
        var fileID: UInt64 = 0
    }

    static func scan(_ root: URL, workers: Int = 4) throws -> ScanResult {
        try DirectoryScanner.scan(root: root, options: ScanOptions(workerCount: workers)).get()
    }

    // MARK: -

    @Test("totals match what the filesystem reports, entry by entry")
    func totalsMatchTheFilesystem() throws {
        var fixture = try FixtureTree(name: "totals")
        defer { fixture.remove() }
        try fixture.grow(directories: 24, filesPerDirectory: 10, bytes: 3000)
        try fixture.file("top-level.mov", bytes: 1_500_000)
        try fixture.file("nested/deep/deeper/deepest/tiny.txt", bytes: 3)

        let result = try Self.scan(fixture.root)
        let found = Self.entries(result.inventory)

        for (relative, bytes) in fixture.files {
            let entry = try #require(found["/" + relative], "missing \(relative)")
            #expect(entry.logical == Int64(bytes), "logical size of \(relative)")
        }
        #expect(result.inventory.totalAllocated == fixture.allocatedBytes())
        #expect(result.inventory.isCompletelyCovered)
        #expect(!result.wasCancelled)
    }

    @Test("the two engines agree about the same tree", arguments: [1, 2, 4])
    func enginesAgree(workers: Int) throws {
        var fixture = try FixtureTree(name: "agreement")
        defer { fixture.remove() }
        try fixture.grow(directories: 12, filesPerDirectory: 6, bytes: 2048)
        try fixture.file(".hidden-config", bytes: 128)
        try fixture.file("Media/100% ready #1.mov", bytes: 210)
        try fixture.file("Media/holiday.mov", bytes: 900_000)
        try fixture.file("Media/notes.pdf", bytes: 4096, modified: Date(timeIntervalSince1970: 1_100_000_000))
        try fixture.directory("Photos.photoslibrary/database")
        try fixture.file("Photos.photoslibrary/database/index.sqlite", bytes: 60_000)
        try fixture.symbolicLink("shortcut.mov", to: "Media/holiday.mov")
        // A second name for one set of bytes. "A second name for the same
        // bytes is counted once" is an invariant, and until the reference
        // engine learned about inodes there was nothing to check it against.
        try fixture.file("Media/linked.mov", bytes: 300_000)
        try fixture.hardLink("Media/linked-again.mov", to: "Media/linked.mov")

        let fast = try Self.scan(fixture.root, workers: workers).inventory
        var referenceOptions = ScanOptions()
        referenceOptions.wantsIdentity = true
        let reference = try FoundationDirectoryScanner.scan(
            root: fixture.root, options: referenceOptions
        ).get().inventory

        let fastEntries = Self.entries(fast)
        let referenceEntries = Self.entries(reference)
        #expect(Set(fastEntries.keys) == Set(referenceEntries.keys))
        for (path, entry) in fastEntries {
            guard let other = referenceEntries[path] else { continue }
            #expect(entry.logical == other.logical, "logical size of \(path)")
            #expect(entry.allocated == other.allocated, "allocated size of \(path)")
            #expect(entry.modified == other.modified, "modified date of \(path)")
            #expect(entry.kind == other.kind, "kind of \(path)")
            // Every flag both engines are supposed to decide, not just
            // directory-ness. A package and what is inside one were never
            // compared, and the reference engine was not setting the second
            // one at all — so this agreed about a field that was always false
            // on one side of it.
            for (flag, what) in Self.comparedFlags {
                #expect(
                    entry.flags.contains(flag) == other.flags.contains(flag),
                    "\(what) of \(path)"
                )
            }
            #expect(entry.fileID == other.fileID, "file id of \(path)")
        }
        #expect(fast.totalAllocated == reference.totalAllocated)
        #expect(fast.count == reference.count)
    }

    @Test("a symbolic link is a name, not a second copy of the tree")
    func symbolicLinksAreNotFollowed() throws {
        var fixture = try FixtureTree(name: "symlinks")
        defer { fixture.remove() }
        try fixture.file("real/big.bin", bytes: 500_000)
        try fixture.symbolicLink("loop", to: "")
        try fixture.symbolicLink("alias", to: "real")

        let result = try Self.scan(fixture.root)
        let found = Self.entries(result.inventory)
        #expect(found["/alias"]?.flags.contains(.symbolicLink) == true)
        #expect(found["/alias"]?.allocated == 0)
        #expect(found["/alias/big.bin"] == nil, "the scan walked through a link")
        // A link to the root would never terminate if it were followed.
        #expect(found["/loop/loop"] == nil)
        #expect(result.inventory.totalAllocated == fixture.allocatedBytes())
    }

    @Test("a second name for the same bytes is counted once")
    func hardLinksCountOnce() throws {
        var fixture = try FixtureTree(name: "hardlinks")
        defer { fixture.remove() }
        try fixture.file("originals/movie.mov", bytes: 400_000)
        try fixture.hardLink("elsewhere/same-movie.mov", to: "originals/movie.mov")

        let result = try Self.scan(fixture.root)
        let found = Self.entries(result.inventory)
        let first = try #require(found["/originals/movie.mov"])
        let second = try #require(found["/elsewhere/same-movie.mov"])

        #expect(first.flags.contains(.hardLinked))
        #expect(second.flags.contains(.hardLinked))
        // Both are real files at real paths, so both keep their own size...
        #expect(first.logical == 400_000)
        #expect(second.logical == 400_000)
        // ...but the storage exists once, and the volume total says so.
        #expect(first.allocated + second.allocated == fixture.allocatedBytes())
        #expect(result.inventory.totalAllocated == fixture.allocatedBytes())
    }

    @Test("a folder that cannot be read is reported, not quietly skipped")
    func unreadableFoldersAreReported() throws {
        var fixture = try FixtureTree(name: "denied")
        defer { fixture.remove() }
        try fixture.file("readable/ok.bin", bytes: 8192)
        try fixture.unreadableDirectory("locked")

        let result = try Self.scan(fixture.root)
        let inventory = result.inventory
        #expect(!inventory.isCompletelyCovered)
        #expect(inventory.unreadable.count == 1)
        let hole = try #require(inventory.unreadable.first)
        #expect(inventory.name(of: Int(hole.node)) == "locked")
        #expect(hole.errorCode == EACCES)
        #expect(inventory.flags(of: Int(hole.node)).contains(.unreadable))
        // The root's total is a floor, and carries the mark that says so.
        #expect(inventory.flags(of: 0).contains(.incompleteSubtree))
    }

    @Test("packages are one item, and what is inside them knows it")
    func packagesAreSingleItems() throws {
        var fixture = try FixtureTree(name: "packages")
        defer { fixture.remove() }
        try fixture.file("Apps/Thing.app/Contents/MacOS/Thing", bytes: 250_000)
        try fixture.file("Apps/Thing.app/Contents/Resources/art.png", bytes: 90_000)

        let result = try Self.scan(fixture.root)
        let inventory = result.inventory
        let found = Self.entries(inventory)
        #expect(found["/Apps/Thing.app"]?.flags.contains(.package) == true)
        #expect(found["/Apps/Thing.app/Contents"]?.flags.contains(.insidePackage) == true)
        #expect(found["/Apps/Thing.app/Contents/MacOS/Thing"]?.flags.contains(.insidePackage) == true)

        // A file inside an app is offered for review as the app.
        let binary = try #require((1..<inventory.count).first {
            inventory.name(of: $0) == "Thing" && !inventory.isDirectory($0)
        })
        #expect(inventory.name(of: inventory.reviewableNode(for: binary)) == "Thing.app")
        // And the package's size is everything in it.
        #expect(found["/Apps/Thing.app"].map { $0.logical >= 340_000 } == true)
    }

    @Test("a date the filesystem does not know stays unknown")
    func unknownDatesStayUnknown() throws {
        var fixture = try FixtureTree(name: "dates")
        defer { fixture.remove() }
        let url = try fixture.file("ancient.bin", bytes: 32)
        // Epoch zero is how a filesystem spells "no modification time".
        var times = [timeval(tv_sec: 0, tv_usec: 0), timeval(tv_sec: 0, tv_usec: 0)]
        #expect(utimes(url.path(percentEncoded: false), &times) == 0)

        let inventory = try Self.scan(fixture.root).inventory
        let node = try #require((1..<inventory.count).first { inventory.name(of: $0) == "ancient.bin" })
        #expect(inventory.modified[node] == Inventory.unknownDate)
        #expect(inventory.modifiedDate(of: node) == nil)
    }

    @Test("cancelling stops the walk and says so")
    func cancellationStops() throws {
        var fixture = try FixtureTree(name: "cancel")
        defer { fixture.remove() }
        try fixture.grow(directories: 64, filesPerDirectory: 40, bytes: 64)

        let token = ScanToken()
        token.cancel()
        let result = try DirectoryScanner.scan(root: fixture.root, token: token).get()
        #expect(result.wasCancelled)
        #expect(result.inventory.count < 2560)
    }

    @Test("an enormous scope becomes a stated partial result")
    func entryLimitIsHonest() throws {
        var fixture = try FixtureTree(name: "limit")
        defer { fixture.remove() }
        try fixture.grow(directories: 16, filesPerDirectory: 40, bytes: 32)

        let options = ScanOptions(workerCount: 2, maximumEntries: 100)
        let result = try DirectoryScanner.scan(root: fixture.root, options: options).get()
        #expect(result.reachedEntryLimit)

        // The second half of this used to read `|| result.reachedEntryLimit`,
        // which the line above had just asserted true — so it passed whatever
        // coverage said, and coverage said the partial index was complete.
        #expect(!result.inventory.isCompletelyCovered)
        #expect(result.inventory.flags(of: 0).contains(.stoppedEarly))

        // And a scan that was not stopped says the opposite, or the assertion
        // above would pass on an index that always claims to be partial.
        let whole = try DirectoryScanner.scan(root: fixture.root).get()
        #expect(!whole.reachedEntryLimit)
        #expect(whole.inventory.isCompletelyCovered)

        // Stopping at the limit cancels the token, which is how the walk is
        // stopped — so the one thing a caller must not do is read that flag
        // alone and throw the index away. Both the app and the agent did.
        #expect(result.wasCancelled)
        #expect(result.isUsable)
        #expect(whole.isUsable)
    }

    @Test("a scan somebody cancelled has nothing worth keeping")
    func cancelledScanIsNotUsable() throws {
        var fixture = try FixtureTree(name: "limit-cancel")
        defer { fixture.remove() }
        try fixture.grow(directories: 8, filesPerDirectory: 20, bytes: 32)

        let token = ScanToken()
        token.cancel()
        let result = try DirectoryScanner.scan(root: fixture.root, token: token).get()
        #expect(result.wasCancelled)
        #expect(!result.reachedEntryLimit)
        #expect(!result.isUsable)
    }

    @Test("a folder's path contains the paths of what is in it")
    func pathsNestCleanly() throws {
        var fixture = try FixtureTree(name: "paths")
        defer { fixture.remove() }
        try fixture.file("outer/inner/file.bin", bytes: 64)

        let inventory = try Self.scan(fixture.root).inventory
        let folder = try #require((1..<inventory.count).first { inventory.name(of: $0) == "inner" })
        let file = try #require((1..<inventory.count).first { inventory.name(of: $0) == "file.bin" })

        // A directory path that sometimes ends in a slash makes a folder stop
        // containing its own contents, which silently breaks parent/child
        // deduplication in review and the resolution of a changed path back to
        // a node.
        #expect(!inventory.path(of: folder).hasSuffix("/"))
        #expect(!inventory.rootPath.hasSuffix("/"))
        #expect(inventory.path(of: file).hasPrefix(inventory.path(of: folder) + "/"))
        #expect(inventory.path(of: folder).hasPrefix(inventory.rootPath + "/"))
    }

    @Test("a folder that does not exist fails with a reason")
    func missingRootFails() {
        let missing = URL(filePath: "/nonexistent-\(UUID().uuidString)")
        let result = DirectoryScanner.scan(root: missing)
        guard case .failure(let failure) = result else {
            Issue.record("scanning a missing folder should fail")
            return
        }
        #expect(failure.errorCode == ENOENT)
        #expect(!failure.isPermissionDenied)
    }
}
