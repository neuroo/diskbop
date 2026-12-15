//
//  Scan.swift
//  DiskBopCore
//

import Foundation

/// Reads a tree with the fast engine, and with the reference engine when the
/// filesystem turns out not to answer the way the fast one requires.
///
/// Everything that scans a disk for real goes through here. Call
/// `DirectoryScanner` only when you mean specifically the fast engine, which
/// is what the benchmarks and the agreement test mean.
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
        guard case .success(let result) = fast, !token.isCancelled,
              needsReferenceEngine(result) else { return fast }

        // Twice is the price of an index that is right, and it is paid once
        // per disk: a refresh reads directories through the same reader and
        // marks what it cannot read.
        var fallback = options
        fallback.wantsIdentity = true
        return FoundationDirectoryScanner.scan(
            root: root, options: fallback, token: token, progress: progress
        )
    }

    /// Whether the fast engine's answer says the filesystem does not speak its
    /// language.
    ///
    /// `ENOTSUP` is what the reader returns for a directory that answered with
    /// a different attribute set than it was asked for, and one is enough:
    /// that is a property of the filesystem, not of the folder. Everything
    /// else — permission, a folder that went away mid-scan — is a hole in a
    /// good index, and the reference engine would be twenty times slower about
    /// reaching the same conclusion.
    static func needsReferenceEngine(_ result: ScanResult) -> Bool {
        result.inventory.unreadable.contains { $0.errorCode == ENOTSUP }
    }
}
