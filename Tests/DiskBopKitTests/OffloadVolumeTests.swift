//
//  OffloadVolumeTests.swift
//  DiskBopKitTests
//
//  The feasibility gate on two real volumes, which is the only place the
//  cross-volume path is genuinely exercised: a RAM disk is a different volume
//  with a different filesystem, and `rename` across it fails the way an
//  external disk does.
//
//      DISKBOP_VOLUME_TESTS=1 swift test --filter OffloadVolumeTests
//
//  Opt-in because it attaches and detaches disk images, which is not
//  something a plain `swift test` should do on somebody's machine.
//

import Foundation
import Testing
@testable import DiskBopCore
@testable import DiskBopKit

@Suite("Offload across volumes")
struct OffloadVolumeTests {

    static let isEnabled = ProcessInfo.processInfo.environment["DISKBOP_VOLUME_TESTS"] != nil

    /// A RAM disk, attached for the length of one test.
    private struct RamDisk {
        let device: String
        let volume: URL

        /// `blocks` is in 512-byte sectors: 64 MiB is 131,072 of them.
        init(name: String, blocks: Int = 131_072) throws {
            let attach = try Self.run("/usr/bin/hdiutil", ["attach", "-nomount", "ram://\(blocks)"])
            device = attach.trimmingCharacters(in: .whitespacesAndNewlines)
            _ = try Self.run("/usr/sbin/diskutil", ["eraseVolume", "APFS", name, device])
            volume = URL(filePath: "/Volumes/\(name)")
        }

        func detach() {
            _ = try? Self.run("/usr/bin/hdiutil", ["detach", device, "-force"])
        }

        static func run(_ path: String, _ arguments: [String]) throws -> String {
            let process = Process()
            process.executableURL = URL(filePath: path)
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = Pipe()
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            // hdiutil prints the device node and nothing else.
            // swiftlint:disable:next optional_data_string_conversion
            return String(decoding: data, as: UTF8.self)
        }
    }

    @Test("A copy between two volumes is checked, and the original is trashed", .enabled(if: isEnabled))
    func acrossVolumes() throws {
        let source = try RamDisk(name: "DiskBopFrom")
        defer { source.detach() }
        let destination = try RamDisk(name: "DiskBopTo")
        defer { destination.detach() }

        let file = source.volume.appending(path: "Movies/clip.mov")
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        var data = Data(count: 6_000_000)
        for index in stride(from: 0, to: data.count, by: 512) { data[index] = UInt8(index % 251) }
        try data.write(to: file)

        var status = stat()
        #expect(lstat(file.path(percentEncoded: false), &status) == 0)
        let item = Offload.Item(
            path: file.path(percentEncoded: false),
            relativePath: "Movies/clip.mov",
            bytes: Int64(status.st_size),
            fileID: UInt64(status.st_ino),
            modified: Inventory.referenceSeconds(fromUnix: Int64(status.st_mtimespec.tv_sec)),
            isDirectory: false
        )

        // The two really are different volumes, which is the whole point.
        #expect(!Offload.onSameVolume(file, destination.volume))
        try Offload.check([item], into: destination.volume)

        var trashed: [URL] = []
        let outcome = Offload.move(item, into: destination.volume, trash: { trashed.append($0) })

        let copied = destination.volume.appending(path: "Movies/clip.mov")
        #expect(outcome == .moved(to: copied.path(percentEncoded: false)))
        #expect(trashed == [file])
        // Hashed through the same path the copier uses, so the comparison is
        // of like with like.
        let original = URL(filePath: NSTemporaryDirectory())
            .appending(path: "diskbop-digest-\(UUID().uuidString)")
        try data.write(to: original)
        defer { try? FileManager.default.removeItem(at: original) }
        #expect(try Offload.digest(of: copied) == Offload.digest(of: original))
    }
}
