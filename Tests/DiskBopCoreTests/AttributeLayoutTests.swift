//
//  AttributeLayoutTests.swift
//  DiskBopCoreTests
//
//  The bulk reader parses records at fixed byte offsets, which is only safe
//  while the kernel keeps packing them the way it does now. These tests are
//  the tripwire: every field is checked against what `lstat` says about the
//  same file, so a change in the packing fails here rather than showing
//  someone a wrong size.
//

import Darwin
import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore

@Suite("Attribute layout")
struct AttributeLayoutTests {

    /// Reads one directory through the same request the scanner makes and
    /// hands back what the reader produced, keyed by name.
    private func read(_ directory: URL) throws -> [String: DirectoryEntrySnapshot] {
        let descriptor = open(directory.path(percentEncoded: false), O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        try #require(descriptor >= 0)
        defer { close(descriptor) }

        var list = AttributeRequest.list()
        let capacity = 64 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 16)
        defer { buffer.deallocate() }

        var found: [String: DirectoryEntrySnapshot] = [:]
        while true {
            let count = getattrlistbulk(descriptor, &list, buffer, capacity, AttributeRequest.options)
            try #require(count >= 0, "getattrlistbulk failed: \(String(cString: strerror(errno)))")
            if count == 0 { break }
            var reader = AttributeReader(buffer: buffer, byteCount: capacity, entryCount: Int(count))
            while let entry = try reader.next() {
                found[DirectoryEntrySnapshot.name(of: entry)] = DirectoryEntrySnapshot(entry)
            }
        }
        return found
    }

    @Test("every field agrees with lstat")
    func fieldsMatchStat() throws {
        var fixture = try FixtureTree(name: "layout")
        defer { fixture.remove() }

        try fixture.file("small.txt", bytes: 11)
        try fixture.file("large.bin", bytes: 3_000_000)
        try fixture.file("empty.dat", bytes: 0)
        try fixture.file("dated.mov", bytes: 2048, modified: Date(timeIntervalSince1970: 1_500_000_000))
        try fixture.directory("folder")
        try fixture.symbolicLink("link.txt", to: "small.txt")
        try fixture.hardLink("second-name.bin", to: "large.bin")
        try fixture.file("a name with spaces and é.txt", bytes: 64)

        let entries = try read(fixture.root)
        #expect(entries.count == 8)

        for (name, entry) in entries {
            var info = stat()
            let path = fixture.root.appending(path: name).path(percentEncoded: false)
            try #require(lstat(path, &info) == 0, "lstat \(name)")

            #expect(entry.fileID == info.st_ino, "file id of \(name)")
            #expect(entry.deviceID == info.st_dev, "device of \(name)")
            #expect(entry.flags == info.st_flags, "flags of \(name)")
            #expect(entry.modifiedSeconds == Int64(info.st_mtimespec.tv_sec), "modified of \(name)")

            let isDirectory = (info.st_mode & S_IFMT) == S_IFDIR
            #expect(entry.isDirectory == isDirectory, "kind of \(name)")
            #expect(entry.isSymbolicLink == ((info.st_mode & S_IFMT) == S_IFLNK), "link-ness of \(name)")

            // A directory's record ends after the common group. Everything
            // else — regular files and symlinks alike — carries the file
            // group, and must carry its own bytes rather than the previous
            // entry's.
            if isDirectory {
                #expect(!entry.hasSizes, "\(name) should carry no file sizes")
            } else {
                #expect(entry.hasSizes, "\(name) should carry sizes")
                #expect(entry.logicalSize == info.st_size, "logical size of \(name)")
                #expect(entry.allocatedSize == Int64(info.st_blocks) * 512, "allocated size of \(name)")
                #expect(entry.linkCount == info.st_nlink, "link count of \(name)")
            }
        }
    }

    /// The clone pair is read at an offset that depends on whether the file
    /// group arrived, which is exactly the kind of thing that breaks quietly.
    /// If this fails, the feature that uses it is the thing to drop — not the
    /// offsets, which every other field depends on.
    @Test("a duplicated file is seen to share its storage")
    func clonesAreSeen() throws {
        var fixture = try FixtureTree(name: "clones")
        defer { fixture.remove() }
        let original = try fixture.file("original.bin", bytes: 40_000)
        try fixture.file("plain.bin", bytes: 8_000)
        _ = try fixture.directory("folder")

        // `cp -c` is the same clone Finder's duplicate makes.
        let copy = Process()
        copy.executableURL = URL(filePath: "/bin/cp")
        copy.arguments = ["-c", original.path(percentEncoded: false),
                          fixture.root.appending(path: "clone.bin").path(percentEncoded: false)]
        try copy.run()
        copy.waitUntilExit()
        try #require(copy.terminationStatus == 0)

        let entries = try read(fixture.root)
        let first = try #require(entries["original.bin"])
        let second = try #require(entries["clone.bin"])
        let alone = try #require(entries["plain.bin"])
        let folder = try #require(entries["folder"])

        // Two names, one set of bytes: the copy reports the file it came
        // from, and that file reports itself.
        #expect(first.cloneID != 0)
        #expect(first.cloneID == first.fileID)
        #expect(second.cloneID == first.fileID)
        #expect(first.fileID != second.fileID)

        // An ordinary file is its own storage, and says so.
        #expect(alone.cloneID == alone.fileID)

        // A directory's record has no file group, so its clone id is read at
        // a different offset — and it still has to be the directory's own.
        #expect(folder.cloneID == folder.fileID)

        // And the fields after it are still right, which is the actual worry.
        #expect(first.logicalSize == 40_000)
        #expect(alone.logicalSize == 8_000)
        #expect(folder.isDirectory)
    }

    @Test("hard links are seen as such")
    func hardLinksAreFlagged() throws {
        var fixture = try FixtureTree(name: "links")
        defer { fixture.remove() }
        try fixture.file("original.bin", bytes: 16_384)
        try fixture.hardLink("copy.bin", to: "original.bin")

        let entries = try read(fixture.root)
        #expect(entries["original.bin"]?.isHardLinked == true)
        #expect(entries["copy.bin"]?.isHardLinked == true)
        #expect(entries["original.bin"]?.fileID == entries["copy.bin"]?.fileID)
    }

    @Test("a real directory of the system parses without surprises")
    func systemDirectoryParses() throws {
        let entries = try read(URL(filePath: "/System/Library/Frameworks"))
        #expect(entries.count > 50)
        #expect(entries.keys.contains { $0.hasSuffix(".framework") })
        // The record's shape follows the object type on a live system volume
        // exactly as it does on a fixture, which is the property the fixed
        // offsets depend on.
        for (name, entry) in entries {
            #expect(entry.hasSizes != entry.isDirectory, "shape of \(name)")
            #expect(entry.modifiedSeconds > 1_000_000_000, "modified of \(name)")
        }
    }
}

/// `DirectoryEntry` points into the scanner's buffer, so a test that wants to
/// keep one has to copy it out first.
private struct DirectoryEntrySnapshot {
    let deviceID: Int32
    let fileID: UInt64
    let flags: UInt32
    let modifiedSeconds: Int64
    let linkCount: UInt32
    let logicalSize: Int64
    let allocatedSize: Int64
    let isDirectory: Bool
    let isSymbolicLink: Bool
    let isHardLinked: Bool
    let hasSizes: Bool
    let cloneID: UInt64

    init(_ entry: DirectoryEntry) {
        deviceID = entry.deviceID
        fileID = entry.fileID
        flags = entry.flags
        modifiedSeconds = entry.modifiedSeconds
        linkCount = entry.linkCount
        logicalSize = entry.logicalSize
        allocatedSize = entry.allocatedSize
        isDirectory = entry.isDirectory
        isSymbolicLink = entry.isSymbolicLink
        isHardLinked = entry.isHardLinked
        hasSizes = entry.hasSizes
        cloneID = entry.cloneID
    }

    static func name(of entry: DirectoryEntry) -> String {
        // swiftlint:disable:next optional_data_string_conversion
        String(decoding: entry.name, as: UTF8.self)
    }
}
