//
//  FolderAccessTests.swift
//  DiskBopKitTests
//

import Foundation
import Testing
@testable import DiskBopKit

@MainActor
@Suite("Asking for a folder")
struct FolderAccessTests {

    /// The panel is the grant, and it is the only way to get one — but asking
    /// for what is already allowed is a click that buys nothing and teaches
    /// people not to read the next one. Inside the sandbox this answers false
    /// for everything unchosen, so the panel still opens exactly when it must.
    @Test("a folder that can already be read is not asked about")
    func readableFolderNeedsNoPanel() throws {
        let folder = URL(filePath: NSTemporaryDirectory())
            .appending(path: "diskbop-access-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(count: 8).write(to: folder.appending(path: "a.bin"))

        #expect(FolderAccess.isReadable(folder))
    }

    @Test("a folder that is not there is not readable")
    func missingFolderIsNotReadable() {
        #expect(!FolderAccess.isReadable(URL(filePath: "/nowhere/at/all")))
    }

    /// `O_DIRECTORY` is what makes this a question about a folder. A file
    /// answering yes would have the scanner open something it cannot walk.
    @Test("a file is not a folder that can be read")
    func fileIsNotAReadableFolder() throws {
        let file = URL(filePath: NSTemporaryDirectory())
            .appending(path: "diskbop-access-\(UUID().uuidString).bin")
        try Data(count: 8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        #expect(!FolderAccess.isReadable(file))
    }

    /// A folder nobody may open is exactly the case the panel exists for.
    @Test("a folder with no permissions is asked about")
    func lockedFolderNeedsThePanel() throws {
        let folder = URL(filePath: NSTemporaryDirectory())
            .appending(path: "diskbop-locked-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.path(percentEncoded: false)
        #expect(chmod(path, 0) == 0)
        defer { chmod(path, 0o755); try? FileManager.default.removeItem(at: folder) }

        #expect(!FolderAccess.isReadable(folder))
    }
}
