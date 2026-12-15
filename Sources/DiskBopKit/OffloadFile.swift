//
//  OffloadFile.swift
//  DiskBopKit
//

import Foundation
import CryptoKit
import DiskBopCore

extension Offload {
    struct Stamp: Equatable {
        let volume: Int32
        let file: UInt64
        let bytes: Int64
        let modified: Int
        let nanos: Int
        let change: Int
        let changedNanos: Int
        let directory: Bool

        init(_ url: URL) throws {
            var info = stat()
            guard lstat(url.path, &info) == 0 else { throw Problem.changed }
            try self.init(info)
        }

        init(_ info: stat) throws {
            guard info.st_flags & UInt32(SF_DATALESS) == 0 else { throw Problem.cloud }
            let kind = info.st_mode & S_IFMT
            guard kind == S_IFREG || kind == S_IFDIR else { throw Problem.unsupported }
            volume = info.st_dev
            file = info.st_ino
            directory = kind == S_IFDIR
            bytes = directory ? 0 : info.st_size
            modified = info.st_mtimespec.tv_sec
            nanos = info.st_mtimespec.tv_nsec
            change = info.st_ctimespec.tv_sec
            changedNanos = info.st_ctimespec.tv_nsec
        }

        func matches(_ item: Item) -> Bool {
            guard file != 0, file == item.fileID, item.device == 0 || volume == item.device,
                  directory == item.isDirectory else { return false }
            if directory { return true }
            return item.bytes == bytes && item.modified != Inventory.unknownDate
                && item.modified == Inventory.referenceSeconds(fromUnix: Int64(modified))
        }
    }

    enum Problem: String, LocalizedError {
        case changed = "changed while copying, kept in place"
        case cloud = "available only in the cloud. Download it in Finder first"
        case unsupported = "contains a link or special file. Use Finder for this item"
        case unsafePath = "the destination folder is unavailable or points to another location"
        case stopped
        case metadata = "couldn’t preserve file details. The original is unchanged"
        case verification = "couldn’t verify the copy. The original is unchanged"
        case collision = "a file with this name already exists"

        var errorDescription: String? { rawValue }
    }

    struct Transfer {
        let isCancelled: @Sendable () -> Bool
        let onProgress: @Sendable (Int64) -> Void
        let journal: OffloadJournal?

        func checkCancellation() throws {
            if isCancelled() { throw Problem.stopped }
        }

        /// A transfer only writes to a new file opened exclusively and
        /// verified through the same file descriptor. Neither a stale .part
        /// nor a second copy to the same folder can be overwritten.
        func copyFile(from source: URL, to final: URL, chosen: Stamp) throws {
            let temporary = OffloadJournal.temporary(in: final.deletingLastPathComponent())
            let copied = try copy(source, to: temporary, expected: chosen)
            do {
                try checkCancellation()
                guard try Stamp(temporary) == copied else { throw Problem.verification }
                guard try Stamp(source) == chosen else { throw Problem.changed }
                try Offload.publish(temporary, at: final)
                journal?.finish()
            } catch {
                discard(temporary, id: copied.file)
                throw error
            }
        }

        func copy(_ source: URL, to temporary: URL, expected: Stamp) throws -> Stamp {
            try checkCancellation()
            let sourceFD = open(source.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            guard sourceFD >= 0 else { throw Problem.changed }
            let reading = FileHandle(fileDescriptor: sourceFD, closeOnDealloc: true)
            defer { try? reading.close() }
            var info = stat()
            guard fstat(sourceFD, &info) == 0, try Stamp(info) == expected else { throw Problem.changed }
            let flags = O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW
            let output = open(temporary.path, flags, 0o600)
            guard output >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            let writing = FileHandle(fileDescriptor: output, closeOnDealloc: true)
            defer { try? writing.close() }
            guard fstat(output, &info) == 0 else { throw Problem.verification }
            let mine = info.st_ino
            journal?.track(temporary, identity: mine)
            do {
                let written = try write(reading, to: writing, expected: expected.bytes)
                try checkCancellation()
                let metadata = copyfile_flags_t(COPYFILE_METADATA)
                guard fcopyfile(sourceFD, output, nil, metadata) == 0 else { throw Problem.metadata }
                journal?.track(temporary, identity: mine)
                try writing.synchronize()
                try writing.seek(toOffset: 0)
                let check = try Offload.hash(writing, isCancelled: isCancelled)
                guard written == check, fstat(output, &info) == 0, info.st_size == expected.bytes,
                      info.st_nlink == 1, info.st_ino == mine else { throw Problem.verification }
                let copied = try Stamp(info)
                guard try Stamp(temporary) == copied else { throw Problem.verification }
                guard try Stamp(source) == expected else { throw Problem.changed }
                return copied
            } catch {
                discard(temporary, id: mine)
                throw error
            }
        }

        private func write(
            _ input: FileHandle, to output: FileHandle, expected: Int64
        ) throws -> SHA256.Digest {
            var checksum = SHA256()
            var bytes: Int64 = 0
            while bytes < expected {
                try checkCancellation()
                let data = try input.read(upToCount: Int(min(Int64(Offload.chunkSize), expected - bytes)))
                guard let data, !data.isEmpty else { throw Problem.changed }
                try output.write(contentsOf: data)
                checksum.update(data: data)
                bytes += Int64(data.count)
                onProgress(Int64(data.count))
            }
            return checksum.finalize()
        }

        func discard(_ temporary: URL, id: UInt64) {
            var info = stat()
            guard lstat(temporary.path, &info) == 0 else {
                if errno == ENOENT { journal?.finish() }
                return
            }
            guard info.st_ino == id, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { return }
            if unlink(temporary.path) == 0 { journal?.finish() }
        }
    }

    static func hash(_ handle: FileHandle, isCancelled: @Sendable () -> Bool) throws -> SHA256.Digest {
        var hash = SHA256()
        while true {
            if isCancelled() { throw Problem.stopped }
            let chunk = try handle.read(upToCount: chunkSize) ?? Data()
            if chunk.isEmpty { break }
            hash.update(data: chunk)
        }
        return hash.finalize()
    }
}
