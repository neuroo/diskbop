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
/// 1. **Size**, which the index already knows and which costs nothing.
/// 2. **Sixty-four kilobytes from each end.** Two files the same size that
///    differ at all nearly always differ here, and this reads 128 kB of a
///    forty-gigabyte video to prove it.
/// 3. **The whole file**, for what is left. Only here does DiskBop read a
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
            /// Reading the ends of files.
            case sampling
            /// Reading in full what the samples could not separate.
            case reading
        }

        public var sentence: String {
            switch stage {
            case .sampling:
                "Checking the ends of \(total.formatted()) files… \(done.formatted())"
            case .reading:
                "Reading \(total.formatted()) files that still look alike… \(done.formatted())"
            }
        }
    }

    /// Runs the whole pass. Off the main thread, cancellable between files.
    ///
    /// `read` is the one seam: it is how a test compares files without writing
    /// gigabytes to somebody's disk, and in the app it is always the real read.
    public static func run(
        _ candidates: [Duplicates.Candidate],
        isCloudOnly: (Int32) -> Bool = { _ in false },
        isCancelled: () -> Bool = { false },
        onProgress: (Progress) -> Void = { _ in },
        read: (String, Int64, Int64) throws -> Data = Self.read
    ) -> Duplicates.Report {
        var report = Duplicates.Report()
        let wanted = candidates.filter { candidate in
            guard !isCloudOnly(candidate.node) else {
                report.skippedCloudOnly += 1
                return false
            }
            return true
        }
        guard wanted.count > 1 else { return report }

        // Sieve two: the ends of each file, which is nearly always enough to
        // tell two same-sized files apart.
        var bySample: [SampleKey: [Duplicates.Candidate]] = [:]
        var done = 0
        for candidate in wanted {
            if isCancelled() {
                report.wasStopped = true
                return report
            }
            done += 1
            onProgress(Progress(
                stage: .sampling,
                done: done,
                total: wanted.count,
                bytesRead: report.bytesRead
            ))
            guard let sample = sample(candidate, read: read, report: &report) else { continue }
            bySample[sample, default: []].append(candidate)
        }

        // Sieve three: what is left is read in full, because a sample is not
        // an answer.
        let survivors = bySample.values.filter { $0.count > 1 }
        let total = survivors.reduce(0) { $0 + $1.count }
        done = 0
        var groups: [Duplicates.Group] = []
        for run in survivors {
            var byDigest: [String: [Duplicates.Candidate]] = [:]
            for candidate in run {
                if isCancelled() {
                    report.wasStopped = true
                    report.groups = groups.sorted { $0.recoverable > $1.recoverable }
                    return report
                }
                done += 1
                onProgress(Progress(
                    stage: .reading,
                    done: done,
                    total: total,
                    bytesRead: report.bytesRead
                ))
                guard let digest = digest(candidate, read: read, report: &report) else { continue }
                byDigest[digest, default: []].append(candidate)
            }
            for same in byDigest.values where same.count > 1 {
                groups.append(group(same))
            }
        }

        report.groups = groups.sorted { $0.recoverable > $1.recoverable }
        return report
    }

    // MARK: - The sieves

    /// The ends of a file, and its size. A file shorter than two samples is
    /// read whole here, which is the same answer for less work.
    private struct SampleKey: Hashable {
        let bytes: Int64
        let head: Data
        let tail: Data
    }

    private static func sample(
        _ candidate: Duplicates.Candidate,
        read: (String, Int64, Int64) throws -> Data,
        report: inout Duplicates.Report
    ) -> SampleKey? {
        let span = Int64(Duplicates.sampleBytes)
        do {
            let head = try read(candidate.path, 0, min(span, candidate.bytes))
            let tailStart = max(0, candidate.bytes - span)
            let tail = candidate.bytes > span
                ? try read(candidate.path, tailStart, candidate.bytes - tailStart)
                : Data()
            report.bytesRead += Int64(head.count + tail.count)
            return SampleKey(bytes: candidate.bytes, head: head, tail: tail)
        } catch {
            // A file that cannot be read is never reported as anything. It is
            // counted, and it is left alone.
            report.unreadable += 1
            return nil
        }
    }

    /// The whole file, hashed as it streams past.
    private static func digest(
        _ candidate: Duplicates.Candidate,
        read: (String, Int64, Int64) throws -> Data,
        report: inout Duplicates.Report
    ) -> String? {
        var hash = SHA256()
        var offset: Int64 = 0
        do {
            while offset < candidate.bytes {
                let length = min(Int64(Duplicates.chunkBytes), candidate.bytes - offset)
                let chunk = try read(candidate.path, offset, length)
                if chunk.isEmpty { break }
                hash.update(data: chunk)
                report.bytesRead += Int64(chunk.count)
                offset += Int64(chunk.count)
            }
        } catch {
            report.unreadable += 1
            return nil
        }
        report.filesRead += 1
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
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
