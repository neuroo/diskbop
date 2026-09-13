//
//  StoredState.swift
//  DiskBop
//

import Foundation
import DiskBopCore

/// Everything DiskBop has written about one disk.
///
/// One list, because two places forget a disk — the card's menu and the
/// storage settings — and they had drifted into the same incomplete answer:
/// both removed the index and the history, neither removed the media table, so
/// "forget this disk" left what Spotlight had said about somebody's photos
/// sitting in the container.
enum StoredState {

    /// The files a disk owns, for measuring or for removing.
    ///
    /// **Not the operations journal.** That is the note saying a copy to this
    /// disk was interrupted and which folder holds its half-written files;
    /// deleting it would strand those files on somebody's disk with nothing
    /// left that knows to sweep them. Forgetting a disk is about what DiskBop
    /// remembers, not about leaving litter behind.
    static func files(for identity: VolumeIdentity) -> [URL] {
        [
            AppSupport.indexFile(for: identity.rawValue),
            AppSupport.mediaFile(for: identity.rawValue)
        ].compactMap { $0 }
    }

    /// Removes everything DiskBop knows about a disk. Nothing on the disk
    /// itself changes.
    static func forget(_ identity: VolumeIdentity) {
        for url in files(for: identity) {
            try? FileManager.default.removeItem(at: url)
        }
        HistoryStore.forget(identity)
    }
}
