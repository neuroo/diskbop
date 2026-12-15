//
//  IndexedMedia.swift
//  DiskBopKit
//

import DiskBopCore
import Foundation

/// A Spotlight query at "/" can collect every image on a machine, including
/// unscanned locations, packages and files that already have up-to-date rows.
/// For large scopes, resolve known files individually and keep one record in
/// flight. All I/O is on a utility thread. No file contents are opened here.
enum IndexedMedia {
    static func collect(
        in index: Inventory,
        table: MediaTable,
        token: ScanToken,
        progress: @Sendable (Int) -> Void,
        read: (String) -> SpotlightGatherer.Record? = SpotlightGatherer.record(forPath:)
    ) -> MediaTable? {
        var result = table
        var processed = 0
        var found = false
        var next = DispatchTime.now().uptimeNanoseconds
        table.visitStale(in: index, token: token) { node in
            guard !token.isCancelled else { return }
            processed += 1
            if processed.isMultiple(of: 64), DispatchTime.now().uptimeNanoseconds >= next {
                progress(processed)
                next = DispatchTime.now().uptimeNanoseconds + 250_000_000
            }
            guard index.fileID[node] != 0,
                  index.flags(of: node).isDisjoint(with: [.dataless, .duplicateLink, .unreadable]) else {
                return
            }
            autoreleasepool {
                let path = index.path(of: node)
                guard let record = read(path), record.path == path else { return }
                result.absorb(record, at: node, in: index)
                found = true
            }
        }
        guard !token.isCancelled, found else { return nil }
        result.gatheredAt = Date()
        return result
    }
}

extension AppModel {
    func gatherIndexedMedia(for disk: Disk, in index: Inventory, using gatherer: SpotlightGatherer) async {
        let version = disk.mediaRevision
        let scope = disk.scopeID
        let table = disk.mediaTable
        let token = gatherer.stop
        let result = await withTaskCancellationHandler {
            await ScanThread.run("media-index", quality: .utility) {
                IndexedMedia.collect(in: index, table: table, token: token) { count in
                    Task { @MainActor in
                        guard disk.mediaGatherer === gatherer else { return }
                        disk.mediaGathered = count
                    }
                }
            }
        } onCancel: { token.cancel() }
        guard let result, !token.isCancelled, !Task.isCancelled, disk.mediaGatherer === gatherer,
              disk.mediaRevision == version, disk.scopeID == scope,
              disk.inventory?.generation == index.generation else { return }
        disk.mediaTable = result
        saveMediaTable(for: disk)
    }
}
