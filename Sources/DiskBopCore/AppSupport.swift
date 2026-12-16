//
//  AppSupport.swift
//  DiskBopCore
//

import Foundation

/// `~/Library/Application Support/DiskBop/`, or the sandbox container's
/// equivalent — asking for the directory rather than building the path is what
/// makes those the same line of code.
///
/// There is exactly one path derivation in the app, so nothing can end up
/// writing outside the container by constructing a path of its own.
public enum AppSupport {

    public static let directoryName = "DiskBop"

    /// `nil` if the folder cannot be made. The app still works; it just
    /// forgets what it knew between launches.
    public static func directory() -> URL? {
        guard let base = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first else { return nil }

        let folder = base.appending(path: directoryName, directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        return folder
    }

    /// Where every disk's index is kept.
    public static func indexesFolder() -> URL? {
        guard let directory = directory() else { return nil }
        let folder = directory.appending(path: "Indexes", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// A disk's identity as a filename.
    ///
    /// The identity is ours, but it still becomes a path component, so it is
    /// reduced to characters that cannot mean anything to a path. One
    /// derivation, because two spellings of this rule are two folders: what one
    /// of them writes, the other cannot find.
    public static func safeName(for identity: String) -> String {
        String(identity.map { $0.isLetter || $0.isNumber ? $0 : "-" })
    }

    /// What a disk's index file is called. Used by the app and by the
    /// background agent, so a disk that comes back finds its own index and
    /// nobody else's whichever of the two wrote it.
    public static func indexFileName(for identity: String) -> String {
        "\(safeName(for: identity)).idx"
    }

    /// Where a disk's index is kept.
    public static func indexFile(for identity: String) -> URL? {
        indexesFolder()?.appending(path: indexFileName(for: identity))
    }

    /// The file the background agent holds an exclusive `flock` on for as
    /// long as it runs. Beside the status file, and for the same reason.
    public static func agentLockFile() -> URL? {
        indexesFolder()?.appending(path: "agent.lock")
    }

    /// What the background agent says it is doing, beside the indexes it is
    /// keeping current.
    ///
    /// Deliberately not next to `disks.json`. launchd watches the folder above
    /// for the app's own changes and starts the agent again when it finds one;
    /// a status file written into that same folder would be the agent
    /// restarting itself once a minute, forever.
    public static func agentStatusFile() -> URL? {
        indexesFolder()?.appending(path: "status.json")
    }

    /// Where a disk's media table is kept, beside its index and named the same
    /// way. Never written for an encrypted disk.
    public static func mediaFile(for identity: String) -> URL? {
        indexFile(for: identity)?.deletingPathExtension().appendingPathExtension("media")
    }

    public static func disksFile() -> URL? {
        directory()?.appending(path: "disks.json")
    }

    /// Both processes replace files atomically. A long-lived URL can still
    /// cache the previous file's date after the replacement has been committed.
    package static func modificationDate(of url: URL) -> Date? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        let time = info.st_mtimespec
        let seconds = TimeInterval(time.tv_sec) - Date.timeIntervalBetween1970AndReferenceDate
        return Date(timeIntervalSinceReferenceDate: seconds + TimeInterval(time.tv_nsec) / 1e9)
    }

    /// Where a copy that was interrupted is noted down, so its part files can
    /// be swept the next time that disk turns up.
    ///
    /// `creating` is what separates writing the note from looking for one: a
    /// disk that never had a copy interrupted should not have a folder made
    /// for it on every mount.
    public static func operationFile(for identity: String, creating: Bool = false) -> URL? {
        guard let directory = directory() else { return nil }
        let folder = directory.appending(path: "Operations", directoryHint: .isDirectory)
        if creating {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        return folder.appending(path: "\(safeName(for: identity)).json")
    }

    /// DiskBop's own folder, resolved once.
    ///
    /// Everything the app and the agent write lands in here, and when someone
    /// authorises their home folder this sits *inside the scope being watched*
    /// — so those writes arrive back as changes to react to. Whatever is here
    /// must never become work. See `IndexUpkeep.isOwnWrite`.
    ///
    /// One spelling, and no trailing slash. `path(percentEncoded:)` puts one
    /// on a URL built with `.isDirectory` and FSEvents never reports one, so
    /// with the slash left on the comparison below never matched and nothing
    /// DiskBop wrote was recognised as its own.
    public static let ownPath: String? = directory().map {
        var path = $0.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }
}
