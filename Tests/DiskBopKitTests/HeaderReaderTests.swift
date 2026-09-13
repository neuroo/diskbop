//
//  HeaderReaderTests.swift
//  DiskBopKitTests
//
//  The opt-in reader, on real files made here. The point of these is the
//  promise: it reads the header and never decodes the picture, and it never
//  touches a file that lives only in iCloud.
//

import AppKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import DiskBopCore
@testable import DiskBopKit

@Suite("Reading dates from files")
struct HeaderReaderTests {

    /// A tiny JPEG with an EXIF date and a camera in it.
    private func makeImage(at url: URL, taken: String, camera: String, side: Int = 8) throws {
        let image = NSImage(size: NSSize(width: side, height: side))
        image.lockFocus()
        NSColor.systemTeal.setFill()
        NSRect(x: 0, y: 0, width: side, height: side).fill()
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation,
              let source = CGImageSourceCreateWithData(tiff as CFData, nil),
              let destination = CGImageDestinationCreateWithURL(
                  url as CFURL, UTType.jpeg.identifier as CFString, 1, nil
              ) else {
            Issue.record("could not make a fixture image")
            return
        }
        let properties: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: taken],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: camera],
        ]
        CGImageDestinationAddImageFromSource(destination, source, 0, properties as CFDictionary)
        CGImageDestinationFinalize(destination)
    }

    @Test("The date taken and the camera come out of the header")
    func readsTheHeader() throws {
        let folder = URL(filePath: NSTemporaryDirectory())
            .appending(path: "diskbop-header-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let url = folder.appending(path: "shot.jpg")
        try makeImage(at: url, taken: "2019:08:03 10:00:00", camera: "iPhone 12")

        let read = try #require(HeaderReader.readImage(1, at: url.path(percentEncoded: false)))
        // The size is whatever the file says it is — a Retina backing store
        // writes twice what was asked for, and the header is the authority.
        #expect(read.width > 0)
        #expect(read.width == read.height)
        #expect(read.camera?.contains("iPhone 12") == true)
        let taken = try #require(read.taken)
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: taken)
        #expect(parts.year == 2019)
        #expect(parts.month == 8)
        #expect(parts.day == 3)
    }

    @Test("A file only in iCloud is never opened, and is counted instead")
    func skipsCloudOnly() async {
        let outcome = await HeaderReader.read(
            [HeaderReader.Wanted(
                fileID: 1,
                path: "/nowhere/ghost.heic",
                isVideo: false,
                isCloudOnly: true
            )],
            parallelism: 1
        )
        #expect(outcome.reads.isEmpty)
        #expect(outcome.skippedCloudOnly == 1)
    }

    @Test("A hard disk is read one file at a time")
    func oneAtATimeOnASpinningDisk() {
        #expect(HeaderReader.parallelism(for: .rotational) == 1)
        #expect(HeaderReader.parallelism(for: .solidState) == 4)
    }

    /// The promise is that it reads the header, not the picture. Two things
    /// follow from that and both are observable: the values still arrive when
    /// the picture itself is nonsense, and reading a pile of large images
    /// never costs the memory a decoded one would.
    @Test("It reads the header, not the picture")
    func neverDecodesPixels() throws {
        let folder = URL(filePath: NSTemporaryDirectory())
            .appending(path: "diskbop-header-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let url = folder.appending(path: "big.jpg")
        try makeImage(at: url, taken: "2018:05:06 07:08:09", camera: "iPhone 12", side: 1_200)

        // The header is at the front of a JPEG and the picture is the rest of
        // it. Overwrite the picture and the header still answers.
        var bytes = try Data(contentsOf: url)
        let keep = try #require(bytes.range(of: Data([0xFF, 0xDA]))).upperBound + 16
        try #require(keep < bytes.count)
        for index in keep..<bytes.count { bytes[index] = 0x5A }
        try bytes.write(to: url)

        let read = try #require(HeaderReader.readImage(1, at: url.path(percentEncoded: false)))
        #expect(read.camera?.contains("iPhone 12") == true)
        #expect(read.width > 0)
        let taken = try #require(read.taken)
        #expect(Calendar.current.component(.year, from: taken) == 2018)
    }

    @Test("Reading a pile of large photos costs no decoded frames")
    func costsNoMemory() throws {
        let folder = URL(filePath: NSTemporaryDirectory())
            .appending(path: "diskbop-header-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        var wanted: [HeaderReader.Wanted] = []
        for index in 0..<8 {
            let url = folder.appending(path: "shot-\(index).jpg")
            try makeImage(at: url, taken: "2021:01:02 03:04:05", camera: "Sony", side: 1_500)
            wanted.append(HeaderReader.Wanted(
                fileID: UInt64(index),
                path: url.path(percentEncoded: false),
                isVideo: false,
                isCloudOnly: false
            ))
        }

        // One warm read, so the measurement is of the work and not of the
        // first file being opened.
        _ = HeaderReader.readImage(99, at: wanted[0].path)
        let before = Self.residentBytes()
        for item in wanted { _ = HeaderReader.readImage(item.fileID, at: item.path) }
        let grew = Self.residentBytes() - before

        // Eight of these decoded is about 250 MB. Ten is a wide margin either
        // way, and what is being asserted is the order of magnitude.
        #expect(grew < 10_000_000, "resident grew by \(grew) bytes")
    }

    private static func residentBytes() -> Int64 {
        var info = mach_task_basic_info()
        let size = MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size
        var count = mach_msg_type_number_t(size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int64(info.resident_size) : 0
    }

    @Test("What it found is flagged as having come from a file, not from Spotlight")
    func flagsTheSource() throws {
        let folder = URL(filePath: NSTemporaryDirectory())
            .appending(path: "diskbop-header-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "shot.jpg")
        try makeImage(at: url, taken: "2021:01:02 03:04:05", camera: "Sony ILCE-7M3")

        let read = try #require(HeaderReader.readImage(7, at: url.path(percentEncoded: false)))
        var table = MediaTable()
        table.absorb([read], modified: [7: 1234])

        let entry = try #require(table[7])
        #expect(entry.source.contains(.header))
        #expect(!entry.source.contains(.spotlight))
        #expect(entry.modified == 1234)
        #expect(table.string(entry.camera)?.contains("Sony") == true)
    }
}
