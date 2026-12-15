//
//  AppModel+Duplicates.swift
//  DiskBop
//
//  Finding files that are the same file twice. The one thing in DiskBop that
//  reads what is inside a file without being told to by a preview, and it
//  happens only when somebody presses the button that says it will.
//

import Foundation
import DiskBopCore

/// What a duplicate pass would have to read before it could answer.
struct DuplicateWork: Equatable {
    var files = 0
    var bytes: Int64 = 0
}

@MainActor
extension AppModel {

    /// The estimate counts sizes only. Paths and file reads wait for a click.
    func duplicateWork(for disk: Disk) async -> DuplicateWork {
        guard let inventory = disk.inventory else { return DuplicateWork() }
        return await Self.estimate(
            inventory, children: disk.childIndex, scope: query.scope, hidden: settings.showsHiddenFiles
        )
    }

    nonisolated private static func estimate(
        _ inventory: Inventory, children: ChildIndex?, scope: Int32, hidden: Bool
    ) async -> DuplicateWork {
        let counted = Duplicates.estimate(
            in: inventory, under: scope, children: children ?? ChildIndex(inventory), includeHidden: hidden
        )
        return DuplicateWork(files: counted.files, bytes: counted.bytes)
    }

    func canFindDuplicates(on disk: Disk) -> Bool {
        guard let inventory = disk.inventory else { return false }
        return !disk.isEjecting && !disk.isMap && disk.volume.isMounted && disk.includes(inventory)
    }

    func findDuplicates(on disk: Disk) async {
        guard canFindDuplicates(on: disk), selectedDisk === disk, let inventory = disk.inventory,
              let root = disk.accessURL, disk.duplicateStop == nil else { return }
        let scope = disk.scopeID
        let folder = query.scope
        let hidden = settings.showsHiddenFiles
        let children = disk.childIndex
        let stop = diskWork.begin(ScanToken(), on: disk.identity)
        disk.duplicateStop = stop
        disk.duplicateProgress = DuplicateScan.Progress(stage: .preparing, done: 0, total: 0, bytesRead: 0)
        let granted = root.startAccessingSecurityScopedResource()
        defer {
            if granted { root.stopAccessingSecurityScopedResource() }
            if disk.duplicateStop === stop {
                disk.duplicateProgress = nil
                disk.duplicateStop = nil
            }
            diskWork.end(stop, on: disk.identity)
        }

        let update: @Sendable (DuplicateScan.Progress) -> Void = { [disk] progress in
            Task { @MainActor [weak disk] in
                guard let disk, disk.duplicateStop === stop else { return }
                disk.duplicateProgress = progress
            }
        }
        let report = await withTaskCancellationHandler {
            await Task.detached(priority: .utility) {
                let candidates = Duplicates.candidates(
                    in: inventory,
                    under: folder,
                    children: children ?? ChildIndex(inventory),
                    includeHidden: hidden,
                    token: stop
                )
                return DuplicateScan.run(
                    candidates,
                    isCancelled: { stop.isCancelled },
                    onProgress: update
                )
            }.value
        } onCancel: { stop.cancel() }

        guard disk.scopeID == scope, disk.duplicateStop === stop, !stop.isCancelled,
              disk.inventory?.generation == inventory.generation, canFindDuplicates(on: disk) else { return }
        disk.duplicates = report
        disk.duplicatesTakenAt = Date()
        disk.duplicateScope = folder
        disk.duplicateIncludesHidden = hidden
        disk.duplicatesOfIndex = inventory.generation
        disk.duplicatesOutOfDate = disk.inventory?.revision != inventory.revision
    }

    func stopFindingDuplicates(on disk: Disk) {
        disk.duplicateStop?.cancel()
        disk.duplicateStop = nil
        disk.duplicateProgress = nil
    }

    /// Adds every member of a group except one to the review list.
    ///
    /// The one left out is the one somebody pointed at: choosing which copy to
    /// keep is the whole decision, and DiskBop does not make it. Nothing is
    /// moved by this — the review sheet is still the only thing that moves
    /// anything.
    func chooseOthers(in group: Duplicates.Group, keeping node: Int32, on disk: Disk) {
        guard let inventory = disk.inventory, selectedDisk === disk, disk.allowsFileChanges,
              !duplicatesAreStale(on: disk), group.nodes.contains(node),
              group.nodes.allSatisfy({ $0 > 0 && $0 < inventory.count }) else { return }
        // Never allow "Keep this one" to leave the kept copy selected,
        // including a containing folder chosen on a different screen.
        review.protect(inventory.path(of: Int(node)))
        for other in group.nodes where other != node {
            guard !review.contains(node: other, in: inventory) else { continue }
            review.toggle(node: other, in: inventory)
        }
    }

    /// True when the report was made from an index that has since changed, so
    /// the screen can say it is out of date rather than quietly showing
    /// something that is.
    func duplicatesAreStale(on disk: Disk) -> Bool {
        guard disk.duplicates != nil else { return false }
        guard let inventory = disk.inventory else { return true }
        return disk.duplicatesOutOfDate || disk.duplicatesOfIndex != inventory.generation
            || disk.duplicateScope != query.scope || disk.duplicateIncludesHidden != settings.showsHiddenFiles
    }
}
