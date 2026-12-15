//
//  DuplicateScan.swift
//  DiskBop
//

import CryptoKit
import Foundation

/// Reading the candidates, in the cheapest order that can still be sure.
///
/// Three sieves, each more expensive than the last and each one asked only
/// about what survived the one before:
///
/// 1. Size, which the index already knows and which costs nothing.
/// 2. Sixty-four kilobytes from each end. Two files the same size that
///    differ at all nearly always differ here, and this reads 128 kB of a
///    forty-gigabyte video to prove it.
/// 3. The whole file, for what is left. Only here does DiskBop read a
///    file end to end, and only for files that are already the same size and
///    have the same first and last pages.
///
/// Nothing is ever reported as identical on a sample alone. The last word is
/// always a full read.
public enum DuplicateScan {

    /// Where the work has got to, for the line on screen.
    public struct Progress: Sendable, Equatable {
        public var stage: Stage
        public var done: Int
        public var total: Int
        public var bytesRead: Int64

        public init(stage: Stage, done: Int, total: Int, bytesRead: Int64) {
            self.stage = stage
            self.done = done
            self.total = total
            self.bytesRead = bytesRead
        }

        public enum Stage: Sendable, Equatable {
            case preparing
            /// Reading the ends of files.
            case sampling
            /// Reading in full what the samples could not separate.
            case reading
        }

        public var sentence: String {
            switch stage {
            case .preparing: "Finding files of matching sizes…"
            case .sampling:
                "Checking the ends of \(total.formatted()) files… \(done.formatted())"
            case .reading:
                "Reading \(total.formatted()) files that still look alike… \(done.formatted())"
            }
        }
    }

    public typealias Reader = (String, Int64, Int64) throws -> Data

    /// A fixed-size digest per sample keeps memory independent of how many
    /// bytes are in the sample. Only files with matching ends need a second
    /// read. A short file has already been hashed in full on the first pass.
    public static func run(
        _ candidates: [Duplicates.Candidate],
        isCloudOnly: (Int32) -> Bool = { _ in false },
        isCancelled: () -> Bool = { false },
        onProgress: (Progress) -> Void = { _ in },
        read: Reader? = nil
    ) -> Duplicates.Report {
        var report = Duplicates.Report()
        var ticker = Ticker()
        var samples: [SampleKey: [Duplicates.Candidate]] = [:]
        for (index, candidate) in candidates.enumerated() {
            if isCancelled() { report.wasStopped = true; return report }
            if candidate.cloudOnly || isCloudOnly(candidate.node) {
                report.skippedCloudOnly += 1
                continue
            }
            if ticker.isDue(index, candidates.count) {
                onProgress(Progress(
                    stage: .sampling,
                    done: index,
                    total: candidates.count,
                    bytesRead: report.bytesRead
                ))
            }
            guard let sample = hash(
                candidate, full: false, read: read, stop: isCancelled, report: &report
            ) else { continue }
            let key = SampleKey(bytes: candidate.bytes, digest: sample)
            samples[key, default: []].append(candidate)
        }
        let total = samples.reduce(0) { count, entry in
            count + (entry.value.count > 1 && entry.key.bytes > sampleLimit ? entry.value.count : 0)
        }
        var done = 0
        for (key, run) in samples where run.count > 1 {
            if isCancelled() { report.wasStopped = true; break }
            if key.bytes <= sampleLimit {
                report.groups.append(group(run))
            } else {
                let groups = compare(
                    run,
                    state: (done, total),
                    isCancelled: isCancelled,
                    onProgress: onProgress,
                    read: read,
                    report: &report
                )
                report.groups.append(contentsOf: groups)
                done += run.count
            }
        }
        report.groups.sort { lhs, rhs in
            lhs.recoverable == rhs.recoverable ? lhs.id < rhs.id : lhs.recoverable > rhs.recoverable
        }
        return report
    }

    private static let sampleLimit = Int64(Duplicates.sampleBytes) * 2

    private struct SampleKey: Hashable {
        let bytes: Int64
        let digest: SHA256.Digest
    }

    private struct Ticker {
        private var last: UInt64 = 0

        mutating func isDue(_ index: Int, _ total: Int) -> Bool {
            let now = DispatchTime.now().uptimeNanoseconds
            guard index == 0 || index == total - 1 || now - last >= 100_000_000 else { return false }
            last = now
            return true
        }
    }

    private static func compare(
        _ run: [Duplicates.Candidate],
        state: (done: Int, total: Int),
        isCancelled: () -> Bool,
        onProgress: (Progress) -> Void,
        read: Reader? = nil,
        report: inout Duplicates.Report
    ) -> [Duplicates.Group] {
        var ticker = Ticker()
        var matches: [SHA256.Digest: [Duplicates.Candidate]] = [:]
        for (index, candidate) in run.enumerated() {
            if isCancelled() { report.wasStopped = true; return [] }
            if ticker.isDue(index + state.done, state.total) {
                onProgress(Progress(
                    stage: .reading,
                    done: index + state.done,
                    total: state.total,
                    bytesRead: report.bytesRead
                ))
            }
            guard let digest = hash(
                candidate, full: true, read: read, stop: isCancelled, report: &report
            ) else { continue }
            matches[digest, default: []].append(candidate)
        }
        return matches.values.compactMap { $0.count > 1 ? group($0) : nil }
    }

    private static func hash(
        _ candidate: Duplicates.Candidate,
        full: Bool,
        read: Reader?,
        stop: () -> Bool,
        report: inout Duplicates.Report
    ) -> SHA256.Digest? {
        var hash = SHA256()
        let entire = full || candidate.bytes <= sampleLimit
        do {
            let file = try read == nil ? CheckedFile(candidate) : nil
            defer { try? file?.handle.close() }
            let span = Int64(Duplicates.sampleBytes)
            var offset: Int64 = 0
            repeat {
                if stop() { report.wasStopped = true; return nil }
                let length = entire ? min(Int64(Duplicates.chunkBytes), candidate.bytes - offset) : span
                let data: Data
                if let file {
                    data = try file.range(offset: offset, length: length)
                } else if let read {
                    data = try read(candidate.path, offset, length)
                } else { return nil }
                guard data.count == length else { throw CocoaError(.fileReadCorruptFile) }
                hash.update(data: data)
                report.bytesRead += length
                offset = !entire && offset == 0 ? candidate.bytes - span : offset + length
            } while offset < candidate.bytes
            try file?.verify(candidate)
        } catch {
            report.unreadable += 1
            return nil
        }
        if entire { report.filesRead += 1 }
        return hash.finalize()
    }

    /// Reject replaced, truncated, linked-to and cloud-only files before the
    /// first read. Verify again on the same descriptor after the last chunk.
    private struct CheckedFile {
        let handle: FileHandle
        let original: stat

        init(_ file: Duplicates.Candidate) throws {
            var info = stat()
            guard lstat(file.path, &info) == 0, Self.matches(info, file) else {
                throw CocoaError(.fileReadUnknown)
            }
            let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard descriptor >= 0 else { throw CocoaError(.fileReadUnknown) }
            handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            original = info
            try verify(file)
        }

        private static func matches(_ info: stat, _ file: Duplicates.Candidate) -> Bool {
            guard (info.st_mode & S_IFMT) == S_IFREG, info.st_size == file.bytes,
                  info.st_flags & UInt32(SF_DATALESS) == 0,
                  file.deviceID == 0 || file.deviceID == info.st_dev,
                  file.fileID == 0 || file.fileID == info.st_ino else { return false }
            let modified = Inventory.referenceSeconds(fromUnix: Int64(info.st_mtimespec.tv_sec))
            return file.modified == Inventory.unknownDate || modified == file.modified
        }

        func verify(_ file: Duplicates.Candidate) throws {
            var info = stat()
            guard fstat(handle.fileDescriptor, &info) == 0, Self.matches(info, file),
                  info.st_dev == original.st_dev, info.st_ino == original.st_ino,
                  info.st_mtimespec.tv_sec == original.st_mtimespec.tv_sec,
                  info.st_mtimespec.tv_nsec == original.st_mtimespec.tv_nsec else {
                throw CocoaError(.fileReadUnknown)
            }
        }

        func range(offset: Int64, length: Int64) throws -> Data {
            if offset > 0 { try handle.seek(toOffset: UInt64(offset)) }
            return try handle.read(upToCount: Int(length)) ?? Data()
        }
    }

    private static func group(_ same: [Duplicates.Candidate]) -> Duplicates.Group {
        // Which of these are only another name for bytes that are already
        // here. The first of each storage identity is the one that owns the
        // space; the rest free nothing when they go.
        var seen: Set<UInt64> = []
        var sharing: Set<Int32> = []
        for candidate in same where !seen.insert(candidate.storageID).inserted {
            sharing.insert(candidate.node)
        }
        return Duplicates.Group(
            nodes: same.map(\.node),
            bytes: same.first?.bytes ?? 0,
            sharingStorage: sharing
        )
    }

    /// One range of one file. The only place this feature reads anything.
    public static func read(_ path: String, offset: Int64, length: Int64) throws -> Data {
        let handle = try FileHandle(forReadingFrom: URL(filePath: path))
        defer { try? handle.close() }
        if offset > 0 { try handle.seek(toOffset: UInt64(offset)) }
        return try handle.read(upToCount: Int(length)) ?? Data()
    }
}
