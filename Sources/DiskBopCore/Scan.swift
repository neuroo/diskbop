//
//  Scan.swift
//  DiskBopCore
//

import Foundation

/// Reads a tree with the fast engine, and with the reference engine when the
/// filesystem turns out not to answer the way the fast one requires.
///
/// **This is the fallback the two-engine design is for**, and until now it did
/// not exist: `FoundationDirectoryScanner` was called by tests and by nothing
/// else, so a filesystem that answered `getattrlistbulk` with an attribute set
/// other than the one it was asked for produced a directory DiskBop reported
/// as unreadable — correctly, and uselessly, for every directory on the disk.
///
/// Everything that scans a disk for real goes through here. `DirectoryScanner`
/// stays the thing to call when a caller means specifically the fast engine,
/// which is what the benchmarks and the agreement test mean.
public enum Scan {

    public static func run(
        root: URL,
        options: ScanOptions = ScanOptions(),
        token: ScanToken = ScanToken(),
        progress: (@Sendable (ScanProgress) -> Void)? = nil
    ) -> Result<ScanResult, ScanFailure> {
        let fast = DirectoryScanner.scan(
            root: root, options: options, token: token, progress: progress
        )
        guard case .success(let result) = fast, needsReferenceEngine(result) else { return fast }

        // Reading it twice is the price of an index that is right, and it is
        // paid once per disk rather than per refresh — a refresh re-reads
        // directories through the same reader and marks what it cannot read.
        return FoundationDirectoryScanner.scan(
            root: root, options: options, token: token, progress: progress
        )
    }

    /// Whether the fast engine's answer says the filesystem does not speak its
    /// language.
    ///
    /// `ENOTSUP` is what the reader returns when a directory answered with a
    /// different attribute set than it was asked for. One is enough: that is a
    /// property of the filesystem rather than of the folder, so a second
    /// folder would say the same thing.
    ///
    /// Everything else — permission, a folder that went away mid-scan — is a
    /// hole in a good index and stays one. The reference engine would not do
    /// any better with those, and would be twenty times slower about it.
    static func needsReferenceEngine(_ result: ScanResult) -> Bool {
        result.inventory.unreadable.contains { $0.errorCode == ENOTSUP }
    }
}
