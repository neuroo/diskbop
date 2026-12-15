//
//  StoredState.swift
//  DiskBop
//

import Foundation
import DiskBopCore

/// Everything DiskBop has written about one disk.
///
/// One list, because two places forget a disk — the card's menu and the
/// storage settings — and a list each is how one of them comes to leave what
/// Spotlight said about somebody's photos behind.
enum StoredState {

    /// The files a disk owns, for measuring or for removing.
    ///
    /// Not the operations journal: that is the note saying a copy here was
    /// interrupted and which folder holds its half-written files, and deleting
    /// it strands them with nothing left that knows to sweep them.
    static func files(for identity: VolumeIdentity) -> [URL] {
        [
            AppSupport.indexFile(for: identity.rawValue),
            AppSupport.mediaFile(for: identity.rawValue)
        ].compactMap { $0 }
    }

    /// Clear cached metadata without deleting intentional history and pins.
    static func discardIndex(for identity: VolumeIdentity) {
        for url in files(for: identity) { try? FileManager.default.removeItem(at: url) }
    }

    /// Removes everything DiskBop knows about a disk. Nothing on the disk
    /// itself changes.
    static func forget(_ identity: VolumeIdentity) {
        for url in files(for: identity) {
            try? FileManager.default.removeItem(at: url)
        }
        HistoryWriter.forget(identity)
    }
}
