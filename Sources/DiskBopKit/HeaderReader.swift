//
//  HeaderReader.swift
//  DiskBop
//

import AVFoundation
import Foundation
import ImageIO
import DiskBopCore

/// Reading the date taken out of a file, when Spotlight has no record of it.
///
/// This is the one thing in DiskBop that opens a photo, and it exists only
/// behind a button that says so, per folder, for disks Spotlight has not
/// indexed. It reads the header: ImageIO's property call, which parses
/// metadata without decoding the picture, and AVFoundation's metadata load for
/// a video. The pixels are never decoded and nothing is written anywhere
/// except the media table.
///
/// A file that lives only in iCloud is skipped and counted, because reading it
/// would download it.
enum HeaderReader {

    struct Read: Sendable {
        var fileID: UInt64
        var taken: Date?
        var width: Int32
        var height: Int32
        var duration: Int32
        var camera: String?
    }

    struct Outcome: Sendable {
        var reads: [Read] = []
        var skippedCloudOnly = 0
        var failed = 0
        var wasStopped = false
    }

    /// How many at once. One on a spinning disk, because parallel reads on a
    /// hard drive are slower than serial ones, not faster.
    static func parallelism(for kind: MediaKind) -> Int {
        kind == .rotational ? 1 : 4
    }

    /// One file to read.
    struct Wanted: Sendable {
        let fileID: UInt64
        let path: String
        let isVideo: Bool
        let isCloudOnly: Bool

        var deviceID: Int32 = 0
        var modified: Int32 = Inventory.unknownDate

        init(fileID: UInt64, path: String, isVideo: Bool, isCloudOnly: Bool) {
            self.fileID = fileID
            self.path = path
            self.isVideo = isVideo
            self.isCloudOnly = isCloudOnly
        }

        func isCurrent() -> Bool {
            var info = stat()
            guard fileID != 0, lstat(path, &info) == 0, info.st_ino == fileID,
                  (info.st_mode & S_IFMT) == S_IFREG, info.st_flags & UInt32(SF_DATALESS) == 0,
                  deviceID == 0 || info.st_dev == deviceID else { return false }
            let date = Inventory.referenceSeconds(fromUnix: Int64(info.st_mtimespec.tv_sec))
            return modified == Inventory.unknownDate || modified == date
        }
    }

    /// Reads a list of files. Cancellable, off the main thread, and never
    /// called without somebody pressing the button.
    static func read(
        _ items: [Wanted],
        parallelism: Int,
        isCancelled: @Sendable () -> Bool = { false },
        onProgress: @Sendable (Int) -> Void = { _ in }
    ) async -> Outcome {
        var outcome = Outcome()
        var done = 0

        // One at a time or a few at a time, but never all at once: a thousand
        // open files is a way to make a disk unusable for everything else.
        for chunk in stride(from: 0, to: items.count, by: max(1, parallelism)) {
            if isCancelled() || Task.isCancelled {
                outcome.wasStopped = true
                break
            }
            let slice = Array(items[chunk..<min(chunk + max(1, parallelism), items.count)])
            let reads = await withTaskGroup(of: Read?.self) { group in
                for item in slice {
                    guard !item.isCloudOnly else { continue }
                    group.addTask(priority: .utility) {
                        guard item.isCurrent(), !Task.isCancelled else { return nil }
                        let result = item.isVideo
                            ? await readVideo(item.fileID, at: item.path)
                            : readImage(item.fileID, at: item.path)
                        return item.isCurrent() ? result : nil
                    }
                }
                var found: [Read?] = []
                for await read in group { found.append(read) }
                return found
            }
            outcome.skippedCloudOnly += slice.count(where: \.isCloudOnly)
            outcome.failed += reads.count { $0 == nil }
            outcome.reads.append(contentsOf: reads.compactMap { $0 })
            done += slice.count
            onProgress(done)
        }
        return outcome
    }

    /// ImageIO's property call: it parses the header and never decodes the
    /// image, which is the whole reason this is acceptable at all.
    static func readImage(_ fileID: UInt64, at path: String) -> Read? {
        let url = URL(filePath: path) as CFURL
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url, options) else { return nil }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options)
            as? [CFString: Any] else { return nil }

        var read = Read(fileID: fileID, taken: nil, width: 0, height: 0, duration: 0, camera: nil)
        read.width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.int32Value ?? 0
        read.height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.int32Value ?? 0

        if let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
           let original = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
            read.taken = exifFormatter.date(from: original)
        }
        if let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            let make = tiff[kCGImagePropertyTIFFMake] as? String
            let model = tiff[kCGImagePropertyTIFFModel] as? String
            read.camera = [make, model].compactMap { $0 }.joined(separator: " ")
            if read.camera?.isEmpty == true { read.camera = nil }
        }
        return read
    }

    /// AVFoundation's metadata load, on a file URL. It reads the container's
    /// header, not the frames.
    static func readVideo(_ fileID: UInt64, at path: String) async -> Read? {
        let asset = AVURLAsset(url: URL(filePath: path))
        var read = Read(fileID: fileID, taken: nil, width: 0, height: 0, duration: 0, camera: nil)
        do {
            let duration = try await asset.load(.duration)
            read.duration = Int32(CMTimeGetSeconds(duration).rounded())
            read.taken = try await asset.load(.creationDate)?.load(.dateValue)
            if let track = try await asset.loadTracks(withMediaType: .video).first {
                let size = try await track.load(.naturalSize)
                read.width = Int32(size.width)
                read.height = Int32(size.height)
            }
            let metadata = try await asset.load(.metadata)
            for item in metadata where item.commonKey == .commonKeyMake
                || item.identifier == .quickTimeMetadataModel {
                if let value = try await item.load(.stringValue) {
                    read.camera = value
                    break
                }
            }
        } catch {
            // A file that cannot be read is counted, never guessed about.
            return read.duration == 0 && read.taken == nil ? nil : read
        }
        return read
    }

    /// EXIF's own format, which is not ISO 8601 and never has a time zone.
    private static let exifFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter
    }()
}

extension MediaTable {

    /// Files what the reader found, flagged as having come from a file rather
    /// than from Spotlight.
    mutating func absorb(_ reads: [HeaderReader.Read], modified: [UInt64: Int32]) {
        for read in reads {
            var entry = self[read.fileID] ?? Entry()
            entry.modified = modified[read.fileID] ?? entry.modified
            entry.source.insert(.header)
            if let taken = read.taken {
                entry.taken = Inventory.referenceSeconds(
                    fromUnix: Int64(taken.timeIntervalSince1970)
                )
            }
            if read.width > 0 { entry.width = read.width }
            if read.height > 0 { entry.height = read.height }
            if read.duration > 0 { entry.duration = read.duration }
            if let camera = read.camera { entry.camera = intern(camera) }
            set(entry, for: read.fileID)
        }
    }
}
