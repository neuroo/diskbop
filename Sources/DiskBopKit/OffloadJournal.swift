//
//  OffloadJournal.swift
//  DiskBopKit
//

import Foundation
import DiskBopCore

/// Only a temporary file created by this transfer can be reclaimed. Never
/// search a drive for items that happen to have similar names. A saved
/// record for an encrypted destination would disclose a path after lock.
struct OffloadJournal: Sendable {
    let disk: VolumeIdentity
    let persistent: Bool

    init(disk: VolumeIdentity, persistent: Bool = true) {
        self.disk = disk
        self.persistent = persistent && disk.isStable
    }

    private struct Note: Codable {
        let volume: String
        let path: String
        let fileID: UInt64
        let birthSeconds: Int
        let birthNanos: Int

        init(file: URL, volume: String, status: stat) {
            self.volume = volume
            self.path = file.path
            self.fileID = status.st_ino
            self.birthSeconds = status.st_birthtimespec.tv_sec
            self.birthNanos = status.st_birthtimespec.tv_nsec
        }

        func matches(_ status: stat) -> Bool {
            status.st_ino == fileID && status.st_birthtimespec.tv_sec == birthSeconds
                && status.st_birthtimespec.tv_nsec == birthNanos && status.st_nlink == 1
                && status.st_mode & S_IFMT == S_IFREG
        }
    }

    static func temporary(in parent: URL) -> URL {
        parent.appending(path: ".diskbop-\(UUID().uuidString).part", directoryHint: .notDirectory)
    }

    private static func isTemporary(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        return name.hasPrefix(".diskbop-") && name.hasSuffix(".part")
            && UUID(uuidString: String(name.dropFirst(9).dropLast(5))) != nil
    }

    private static func volume(of file: URL) -> String? {
        try? file.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
    }

    /// The file already exists under an exclusive random name. Refresh the
    /// record after setting metadata since that can change the birth date.
    func track(_ temporary: URL, identity: UInt64) {
        guard persistent, Self.isTemporary(temporary),
              let uuid = Self.volume(of: temporary), VolumeIdentity(uuid: uuid) == disk,
              let file = AppSupport.operationFile(for: disk.rawValue, creating: true) else { return }
        var status = stat()
        guard lstat(temporary.path, &status) == 0, status.st_ino == identity else { return }
        let note = Note(file: temporary, volume: uuid, status: status)
        guard note.matches(status) else { return }
        try? JSONEncoder().encode(note).write(to: file, options: .atomic)
    }

    func finish() {
        guard persistent, let file = AppSupport.operationFile(for: disk.rawValue) else { return }
        try? FileManager.default.removeItem(at: file)
    }

    /// A missing mount, lost grant or volume replacement cannot justify
    /// unlinking a path. An older folder-wide record has no file identity.
    static func sweepIfNeeded(for identity: VolumeIdentity) {
        guard let file = AppSupport.operationFile(for: identity.rawValue),
              let data = try? Data(contentsOf: file) else { return }
        let journal = Self(disk: identity)
        guard let note = try? JSONDecoder().decode(Note.self, from: data),
              VolumeIdentity(uuid: note.volume) == identity else {
            journal.finish()
            return
        }
        let temporary = URL(filePath: note.path, directoryHint: .notDirectory)
        guard isTemporary(temporary), volume(of: temporary.deletingLastPathComponent()) == note.volume else {
            return
        }
        var status = stat()
        if lstat(note.path, &status) == 0 {
            if note.matches(status), unlink(note.path) != 0 { return }
        } else if errno != ENOENT { return }
        journal.finish()
    }
}
