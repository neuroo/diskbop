//
//  RecordWritingTests.swift
//  DiskBopKitTests
//

import Foundation
import Testing
@testable import DiskBopCore
@testable import DiskBopKit

@MainActor
@Suite("Writing disks.json")
struct RecordWritingTests {

    /// `disks.json` lives in the folder launchd watches, so every write of it
    /// starts a stopped agent to find out there was nothing to do. It was
    /// written on every refresh and every capacity reading.
    ///
    /// Against a file of this test's own, deliberately: the first version of
    /// this ran against `AppSupport.disksFile()` and overwrote the real
    /// container's records while proving they were written too often.
    @Test("nothing is written when nothing changed")
    func unchangedRecordsAreNotRewritten() throws {
        let folder = URL(filePath: NSTemporaryDirectory())
            .appending(path: "diskbop-records-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "disks.json")

        func writtenAt() throws -> Date {
            let attributes = try FileManager.default.attributesOfItem(
                atPath: url.path(percentEncoded: false)
            )
            return (attributes[.modificationDate] as? Date) ?? .distantPast
        }

        let first = Data("[{\"name\":\"Studio drive\"}]".utf8)
        var written = AppModel.write(first, to: url, ifDifferentFrom: nil)
        #expect(written == first)
        let stamp = try writtenAt()

        // Twice more with nothing changed: the file is left alone entirely,
        // which is what keeps launchd from starting the agent.
        written = AppModel.write(first, to: url, ifDifferentFrom: written)
        written = AppModel.write(first, to: url, ifDifferentFrom: written)
        #expect(try writtenAt() == stamp)

        // A real change still lands.
        let second = Data("[{\"name\":\"Studio drive\",\"note\":\"blue one\"}]".utf8)
        written = AppModel.write(second, to: url, ifDifferentFrom: written)
        #expect(written == second)
        #expect(try Data(contentsOf: url) == second)

        // A write that cannot happen keeps the old bytes, so the next attempt
        // tries again instead of believing a write that never landed.
        let nowhere = folder.appending(path: "no/such/place/disks.json")
        #expect(AppModel.write(second, to: nowhere, ifDifferentFrom: written) == written)
    }
}
