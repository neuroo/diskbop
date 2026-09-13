//
//  Offload.swift
//  DiskBop
//

import CryptoKit
import Foundation
import DiskBopCore

/// A verified copy to another disk, then the originals to the Trash.
///
/// This is the one part of DiskBop that reads a file end to end, and it does
/// it for the reason the button says: a copy nobody checked is not a backup,
/// and "verified" would be a word rather than a fact. It reads, hashes,
/// re-reads the copy, compares, and only then moves the original to the Trash
/// — through the same Trash call as everywhere else, because nothing in this
/// app deletes.
///
/// Every step is written so that an interruption leaves the original where it
/// is. The order is never "remove, then copy".
enum Offload {

    /// Four mebibytes: large enough that the syscall overhead disappears,
    /// small enough that a stop is felt immediately.
    static let chunkSize = 4 * 1_048_576

    /// A copy needs room for the data plus a margin, or a disk that looked
    /// big enough fills up halfway through.
    static let headroom = 1.05

    struct Item: Sendable, Equatable {
        let path: String
        /// Where it goes, relative to the destination folder.
        let relativePath: String
        let bytes: Int64
        let fileID: UInt64
        let modified: Int32
        let isDirectory: Bool
    }

    enum Outcome: Sendable, Equatable {
        case moved(to: String)
        /// Same volume: renamed into place, nothing copied and nothing
        /// trashed.
        case renamed(to: String)
        case failed(reason: String)
    }

    enum Failure: Error, Equatable {
        case notEnoughRoom(needs: Int64, has: Int64)
        case destinationInsideSource
        case noDestination
    }

    /// Whether the destination can take this, before a single byte is written.
    ///
    /// Order matters: a destination inside something being moved is refused
    /// first, because asking how much room it has is asking about a folder
    /// that is about to be picked up.
    static func check(_ items: [Item], into destination: URL) throws {
        let target = destination.path(percentEncoded: false)
        for item in items where target == item.path || target.hasPrefix(item.path + "/") {
            throw Failure.destinationInsideSource
        }
        let total = items.reduce(0) { $0 + $1.bytes }
        let needed = Int64(Double(total) * headroom)
        let values = try? destination.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey]
        )
        let available = values?.volumeAvailableCapacityForImportantUsage ?? 0
        guard available >= needed else {
            throw Failure.notEnoughRoom(needs: needed, has: available)
        }
    }

    /// Copies one item, checks it, and reports where it went.
    ///
    /// `trash` is passed in rather than called directly so the whole procedure
    /// can be tested without anything reaching a real Trash.
    static func move(
        _ item: Item,
        into destination: URL,
        isCancelled: @Sendable () -> Bool = { false },
        onProgress: @Sendable (Int64) -> Void = { _ in },
        // Injected so the copy-and-check path can be exercised without two
        // real volumes; in the app it is always the real answer.
        sameVolume: (URL, URL) -> Bool = onSameVolume,
        trash: (URL) throws -> Void
    ) -> Outcome {
        let source = URL(filePath: item.path)
        let target = destination.appending(path: item.relativePath)
        let manager = FileManager.default

        do {
            try manager.createDirectory(
                at: target.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        } catch {
            return .failed(reason: "couldn't make the folder for it")
        }

        // Same volume: this is a rename. Nothing is copied, nothing is
        // trashed, and nothing can be lost.
        if sameVolume(source, destination) {
            let final = uncontested(target)
            do {
                try manager.moveItem(at: source, to: final)
                return .renamed(to: final.path(percentEncoded: false))
            } catch {
                return .failed(reason: "couldn't be moved: \(error.localizedDescription)")
            }
        }

        let final = uncontested(target)
        let temporary = final.deletingLastPathComponent()
            .appending(path: ".diskbop-\(final.lastPathComponent).part")

        do {
            let written = try copy(
                from: source,
                to: temporary,
                isCancelled: isCancelled,
                onProgress: onProgress
            )
            guard !isCancelled() else {
                try? manager.removeItem(at: temporary)
                return .failed(reason: "stopped")
            }

            // Dates, permissions, extended attributes and tags travel with it.
            copyMetadata(from: source, to: temporary)

            // Read it back and compare. This is what "checked" means.
            let check = try digest(of: temporary, isCancelled: isCancelled)
            guard check == written else {
                try? manager.removeItem(at: temporary)
                return .failed(reason: "couldn't be checked, kept in place, the copy was removed")
            }

            // The source must still be the file that was chosen (rule 4).
            guard stillTheSame(source, as: item) else {
                try? manager.removeItem(at: temporary)
                return .failed(reason: "changed while copying, kept in place")
            }

            try manager.moveItem(at: temporary, to: final)
            try trash(source)
            return .moved(to: final.path(percentEncoded: false))
        } catch {
            try? manager.removeItem(at: temporary)
            return .failed(reason: error.localizedDescription)
        }
    }

    /// Copies the bytes, hashing them as they pass, and returns the hash.
    private static func copy(
        from source: URL,
        to target: URL,
        isCancelled: @Sendable () -> Bool,
        onProgress: @Sendable (Int64) -> Void
    ) throws -> SHA256.Digest {
        let reading = try FileHandle(forReadingFrom: source)
        defer { try? reading.close() }
        FileManager.default.createFile(atPath: target.path(percentEncoded: false), contents: nil)
        let writing = try FileHandle(forWritingTo: target)
        defer { try? writing.close() }

        var hash = SHA256()
        while true {
            if isCancelled() { break }
            let chunk = try reading.read(upToCount: chunkSize) ?? Data()
            if chunk.isEmpty { break }
            hash.update(data: chunk)
            try writing.write(contentsOf: chunk)
            onProgress(Int64(chunk.count))
        }
        try writing.synchronize()
        return hash.finalize()
    }

    /// Reads a file back and hashes it. The second read is the check.
    static func digest(
        of url: URL,
        isCancelled: @Sendable () -> Bool = { false }
    ) throws -> SHA256.Digest {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while true {
            if isCancelled() { break }
            let chunk = try handle.read(upToCount: chunkSize) ?? Data()
            if chunk.isEmpty { break }
            hash.update(data: chunk)
        }
        return hash.finalize()
    }

    /// "IMG_1234 (2).MOV", the way Finder does it. A name already taken is
    /// never overwritten.
    static func uncontested(_ url: URL) -> URL {
        let manager = FileManager.default
        guard manager.fileExists(atPath: url.path(percentEncoded: false)) else { return url }
        let ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        let folder = url.deletingLastPathComponent()
        for number in 2...999 {
            let name = ext.isEmpty ? "\(base) (\(number))" : "\(base) (\(number)).\(ext)"
            let candidate = folder.appending(path: name)
            if !manager.fileExists(atPath: candidate.path(percentEncoded: false)) {
                return candidate
            }
        }
        return url
    }

    /// Whether the file is still the one that was chosen, by identity and by
    /// the date it was last changed.
    static func stillTheSame(_ url: URL, as item: Item) -> Bool {
        var status = stat()
        guard lstat(url.path(percentEncoded: false), &status) == 0 else { return false }
        guard UInt64(status.st_ino) == item.fileID else { return false }
        let modified = Inventory.referenceSeconds(fromUnix: Int64(status.st_mtimespec.tv_sec))
        return modified == item.modified
    }

    static func onSameVolume(_ source: URL, _ destination: URL) -> Bool {
        let keys: Set<URLResourceKey> = [.volumeIdentifierKey]
        let left = try? source.resourceValues(forKeys: keys).volumeIdentifier
        let right = try? destination.resourceValues(forKeys: keys).volumeIdentifier
        guard let left, let right else { return false }
        return left.isEqual(right)
    }

    /// Dates, permissions, extended attributes and Finder tags.
    private static func copyMetadata(from source: URL, to target: URL) {
        source.path(percentEncoded: false).withCString { from in
            target.path(percentEncoded: false).withCString { to in
                _ = copyfile(from, to, nil, copyfile_flags_t(COPYFILE_METADATA))
            }
        }
    }
}
