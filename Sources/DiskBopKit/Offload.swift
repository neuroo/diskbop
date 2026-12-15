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
        var device: Int32 = 0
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
        let total = items.reduce(Int64(0)) { partial, item in
            let sum = partial.addingReportingOverflow(item.bytes)
            return sum.overflow || item.bytes < 0 ? Int64.max : sum.partialValue
        }
        let estimate = Double(total) * headroom
        let needed = estimate >= Double(Int64.max) ? Int64.max : Int64(estimate.rounded(.up))
        guard let reading = CapacityReader.read(destination) else { throw Failure.noDestination }
        let available = reading.available + (reading.purgeable ?? 0)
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
        isCancelled: @escaping @Sendable () -> Bool = { false },
        onProgress: @escaping @Sendable (Int64) -> Void = { _ in },
        sameVolume: (URL, URL) -> Bool = onSameVolume,
        journal: OffloadJournal? = nil,
        trash: (URL) throws -> Void
    ) -> Outcome {
        let job = Transfer(isCancelled: isCancelled, onProgress: onProgress, journal: journal)
        let source = URL(filePath: item.path, directoryHint: .notDirectory)
        do {
            try job.checkCancellation()
            let chosen = try Stamp(source)
            guard chosen.matches(item) else { throw Problem.changed }
            let target = try prepare(item, at: destination)
            let final = uncontested(target)
            try job.checkCancellation()
            if sameVolume(source, destination) {
                guard try Stamp(source) == chosen else { throw Problem.changed }
                try publish(source, at: final)
                return .renamed(to: final.path)
            }
            if chosen.directory {
                try job.copyTree(from: source, to: final, chosen: item)
            } else {
                try job.copyFile(from: source, to: final, chosen: chosen)
            }
            guard !isCancelled(), try Stamp(source) == chosen else {
                return .failed(reason: "a verified copy was saved. The original was kept in place")
            }
            do {
                try trash(source)
            } catch {
                return .failed(reason: "copy saved at \(final.path). Couldn’t move the original to the Trash")
            }
            return .moved(to: final.path)
        } catch {
            return .failed(reason: error.localizedDescription)
        }
    }

    /// Build missing parent folders one at a time. Never walk through a
    /// symlink or an unrelated mount in the destination hierarchy.
    private static func prepare(_ item: Item, at destination: URL) throws -> URL {
        let pieces = item.relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard destination.isFileURL, let name = pieces.last,
              pieces.allSatisfy({ !$0.isEmpty && $0 != ".." && $0 != "." && !$0.utf8.contains(0) })
        else { throw Problem.unsafePath }
        let root = try Stamp(destination)
        guard root.directory else { throw Problem.unsafePath }
        let source = URL(filePath: item.path).resolvingSymlinksInPath().path
        let actual = destination.resolvingSymlinksInPath().path
        guard actual != source, !actual.hasPrefix(source + "/") else { throw Problem.unsafePath }
        var parent = destination
        for component in pieces.dropLast() {
            parent.append(component: String(component), directoryHint: .isDirectory)
            if mkdir(parent.path, 0o755) != 0, errno != EEXIST { throw Problem.unsafePath }
            let folder = try Stamp(parent)
            guard folder.directory, folder.volume == root.volume else { throw Problem.unsafePath }
        }
        return parent.appending(component: String(name), directoryHint: .notDirectory)
    }

    static func publish(_ source: URL, at destination: URL) throws {
        guard renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { throw Problem.collision }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    static func digest(
        of url: URL,
        isCancelled: @Sendable () -> Bool = { false }
    ) throws -> SHA256.Digest {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try hash(handle, isCancelled: isCancelled)
    }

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
    static func onSameVolume(_ source: URL, _ destination: URL) -> Bool {
        let keys: Set<URLResourceKey> = [.volumeIdentifierKey]
        let left = try? source.resourceValues(forKeys: keys).volumeIdentifier
        let right = try? destination.resourceValues(forKeys: keys).volumeIdentifier
        guard let left, let right else { return false }
        return left.isEqual(right)
    }

    /// Dates, permissions, extended attributes and Finder tags.
}
