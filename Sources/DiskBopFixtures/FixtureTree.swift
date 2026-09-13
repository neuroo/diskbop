//
//  FixtureTree.swift
//  DiskBopFixtures
//
//  A directory tree with every shape the scanner has to get right, built from
//  code so a failure can be reproduced exactly rather than described.
//

import Darwin
import Foundation

public struct FixtureTree {

    public let root: URL
    /// Relative path to the bytes written there, for checking totals.
    public private(set) var files: [String: Int] = [:]
    /// Relative paths that must not contribute storage a second time.
    public private(set) var duplicateLinks: Set<String> = []
    public private(set) var unreadableDirectories: [String] = []

    public init(name: String = "fixture") throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "diskbop-tests", directoryHint: .isDirectory)
            .appending(path: "\(name)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    public func remove() {
        // Anything made unreadable has to be opened up again or the delete
        // fails and the next run inherits it.
        for relative in unreadableDirectories {
            chmod(root.appending(path: relative).path(percentEncoded: false), 0o755)
        }
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Building

    @discardableResult
    public mutating func directory(_ relative: String) throws -> URL {
        let url = root.appending(path: relative, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    public mutating func file(_ relative: String, bytes: Int, modified: Date? = nil) throws -> URL {
        let url = root.appending(path: relative)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data(repeating: 0x62, count: bytes).write(to: url)
        if let modified {
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        }
        files[relative] = bytes
        return url
    }

    /// A second name for bytes that already exist. Its storage must be counted
    /// once for the volume, not once per name.
    public mutating func hardLink(_ relative: String, to existing: String) throws {
        let url = root.appending(path: relative)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try FileManager.default.linkItem(at: root.appending(path: existing), to: url)
        duplicateLinks.insert(relative)
    }

    public mutating func symbolicLink(_ relative: String, to target: String) throws {
        let url = root.appending(path: relative)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: root.appending(path: target))
    }

    /// A directory the process cannot read, which must become stated missing
    /// coverage rather than a silently smaller total.
    public mutating func unreadableDirectory(_ relative: String) throws {
        let url = try directory(relative)
        try Self.file("\(relative)/hidden-from-us.bin", bytes: 4096, in: root)
        chmod(url.path(percentEncoded: false), 0o000)
        unreadableDirectories.append(relative)
    }

    private static func file(_ relative: String, bytes: Int, in root: URL) throws {
        try Data(repeating: 0x62, count: bytes).write(to: root.appending(path: relative))
    }

    /// A tree wide and deep enough to exercise the frontier, with a known
    /// number of entries.
    public mutating func grow(directories: Int, filesPerDirectory: Int, bytes: Int = 1024) throws {
        for index in 0..<directories {
            let branch = "branch-\(index / 8)/leaf-\(index % 8)"
            for file in 0..<filesPerDirectory {
                try self.file("\(branch)/file-\(file).dat", bytes: bytes)
            }
        }
    }

    // MARK: - Reference figures, measured with stat rather than assumed

    /// What the filesystem says these files take, which is not what they were
    /// written as: a 1 KB file occupies a 4 KB block.
    public func allocatedBytes(excludingDuplicateLinks: Bool = true) -> Int64 {
        var total: Int64 = 0
        for relative in files.keys where !(excludingDuplicateLinks && duplicateLinks.contains(relative)) {
            var info = stat()
            if lstat(root.appending(path: relative).path(percentEncoded: false), &info) == 0 {
                total += Int64(info.st_blocks) * 512
            }
        }
        return total
    }
}
