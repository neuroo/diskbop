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

    /// What a pass would have to read, said before anybody starts one.
    ///
    /// It walks the tree, so it belongs in a `.task` and never in a view's
    /// body — and it caches nothing back onto the disk, because writing to
    /// observable state while a body is being evaluated invalidates the view
    /// that is being built and the window renders forever.
    func duplicateWork(for disk: Disk) -> DuplicateWork {
        guard let inventory = disk.inventory else { return DuplicateWork() }
        let children = disk.childIndex ?? ChildIndex(inventory)
        let counted = Duplicates.work(
            Duplicates.candidates(in: inventory, under: query.scope, children: children)
        )
        return DuplicateWork(files: counted.files, bytes: counted.bytes)
    }

    /// Whether this disk can be asked at all.
    ///
    /// A map is a list of somebody else's files and a disconnected disk is not
    /// here; in both cases there is nothing to read.
    func canFindDuplicates(on disk: Disk) -> Bool {
        !disk.isMap && disk.volume.isMounted && disk.inventory != nil && disk.accessURL != nil
    }

    /// Reads the candidates and groups what turns out to be identical.
    ///
    /// Off the main thread at background priority: this is the heaviest thing
    /// the app does, and it must never be the reason a window stops drawing.
    func findDuplicates(on disk: Disk) async {
        guard canFindDuplicates(on: disk), let inventory = disk.inventory else { return }
        guard disk.duplicateProgress == nil else { return }

        let children = disk.childIndex ?? ChildIndex(inventory)
        disk.childIndex = children
        let candidates = Duplicates.candidates(
            in: inventory,
            under: query.scope,
            children: children
        )
        guard !candidates.isEmpty else {
            disk.duplicates = Duplicates.Report()
            return
        }

        // Which of them are placeholders, decided here where the flags are,
        // so the scan itself never has to know what iCloud is.
        let cloudOnly = Set(candidates.map(\.node).filter {
            inventory.flags(of: Int($0)).contains(.dataless)
        })
        let stop = ScanToken()
        duplicateStop = stop
        disk.duplicateProgress = DuplicateScan.Progress(
            stage: .sampling,
            done: 0,
            total: candidates.count,
            bytesRead: 0
        )
        defer {
            disk.duplicateProgress = nil
            duplicateStop = nil
        }

        let scoped = disk.accessURL?.startAccessingSecurityScopedResource() ?? false
        let report = await Task.detached(priority: .background) { [weak disk] in
            DuplicateScan.run(
                candidates,
                isCloudOnly: { cloudOnly.contains($0) },
                isCancelled: { stop.isCancelled },
                onProgress: { progress in
                    Task { @MainActor in disk?.duplicateProgress = progress }
                }
            )
        }.value
        if scoped { disk.accessURL?.stopAccessingSecurityScopedResource() }

        disk.duplicates = report
        disk.duplicatesTakenAt = Date()
        disk.duplicatesOfIndex = inventory.generation
    }

    func stopFindingDuplicates() {
        duplicateStop?.cancel()
    }

    /// Adds every member of a group except one to the review list.
    ///
    /// The one left out is the one somebody pointed at: choosing which copy to
    /// keep is the whole decision, and DiskBop does not make it. Nothing is
    /// moved by this — the review sheet is still the only thing that moves
    /// anything.
    func chooseOthers(in group: Duplicates.Group, keeping node: Int32, on disk: Disk) {
        guard let inventory = disk.inventory else { return }
        for other in group.nodes where other != node {
            guard !review.contains(node: other, in: inventory) else { continue }
            review.toggle(node: other, in: inventory)
        }
    }

    /// True when the report was made from an index that has since changed, so
    /// the screen can say it is out of date rather than quietly showing
    /// something that is.
    func duplicatesAreStale(on disk: Disk) -> Bool {
        guard let report = disk.duplicates, !report.isEmpty else { return false }
        guard let inventory = disk.inventory else { return true }
        return disk.duplicatesOfIndex != inventory.generation
    }
}
