//
//  ScanFallbackTests.swift
//  DiskBopCoreTests
//

// ENOTSUP and friends. The analyzer does not see a C constant's origin the
// way it sees a function call, so it reads this import as unused — removing it
// does not compile.
// swiftlint:disable:next unused_import
import Darwin
import Testing
import DiskBopFixtures
@testable import DiskBopCore

@Suite("Falling back to the reference engine")
struct ScanFallbackTests {

    /// The two-engine design says the reference engine is the fallback for a
    /// filesystem that answers `getattrlistbulk` with a different attribute
    /// set than it was asked for. Nothing outside the tests called it, so the
    /// real behaviour was every directory on such a disk being reported
    /// unreadable — correctly, and uselessly.
    @Test("a filesystem that does not answer the fast way sends us to the other engine")
    func notSupportedFallsBack() throws {
        var fixture = try FixtureTree(name: "fallback")
        defer { fixture.remove() }
        try fixture.file("a.bin", bytes: 1_024)

        let result = try DirectoryScanner.scan(root: fixture.root).get()
        #expect(!Scan.needsReferenceEngine(result))

        // What the reader returns when a directory answers with an attribute
        // set other than the one it asked for.
        #expect(Scan.needsReferenceEngine(result.marking(0, ENOTSUP)))
    }

    /// A folder somebody cannot read is a hole in a good index, not a reason
    /// to read the whole disk again twenty times slower.
    @Test("a folder we simply cannot read is not a reason to start over")
    func deniedDoesNotFallBack() throws {
        var fixture = try FixtureTree(name: "fallback-denied")
        defer { fixture.remove() }
        try fixture.file("a.bin", bytes: 1_024)

        let result = try DirectoryScanner.scan(root: fixture.root).get()
        #expect(!Scan.needsReferenceEngine(result.marking(0, EACCES)))
        #expect(!Scan.needsReferenceEngine(result.marking(0, EPERM)))
        #expect(!Scan.needsReferenceEngine(result.marking(0, ENOENT)))
    }

    /// And the ordinary path is the fast engine, unchanged.
    @Test("an ordinary disk is read by the fast engine")
    func ordinaryScanUsesTheFastEngine() throws {
        var fixture = try FixtureTree(name: "fallback-ordinary")
        defer { fixture.remove() }
        try fixture.file("a.bin", bytes: 2_048)
        try fixture.file("deep/b.bin", bytes: 4_096)

        let result = try Scan.run(root: fixture.root).get()
        #expect(result.statistics.engine == DirectoryScanner.engineName)
        #expect(result.inventory.isCompletelyCovered)
        #expect(result.inventory.totalAllocated == fixture.allocatedBytes())
    }
}

private extension ScanResult {

    /// The same result with one directory marked unreadable, so the decision
    /// can be asked about an `errno` no fixture can actually produce.
    func marking(_ node: Int, _ errorCode: Int32) -> ScanResult {
        var copy = inventory
        copy.markUnreadable(node, errorCode: errorCode)
        return ScanResult(
            inventory: copy,
            statistics: statistics,
            wasCancelled: wasCancelled,
            reachedEntryLimit: reachedEntryLimit
        )
    }
}
