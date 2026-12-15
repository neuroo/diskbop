//
//  AppModel+Offload.swift
//  DiskBop
//
//  Running an offload: copy, check, Trash, one item at a time, with the
//  window alive throughout and a journal so an unplug leaves nothing behind.
//

import Foundation
import DiskBopCore

/// What is happening while an offload runs.
struct OffloadRun: Sendable, Equatable {
    var index = 0
    var count = 0
    var bytesDone: Int64 = 0
    var bytesTotal: Int64 = 0
    var isChecking = false
    var destinationName = ""
    /// Bytes a second, from what has actually gone across so far.
    var rate: Double = 0

    var fraction: Double {
        bytesTotal > 0 ? min(1, Double(bytesDone) / Double(bytesTotal)) : 0
    }

    var headline: String {
        isChecking
            ? "Checking \(index) of \(count)"
            : "Copying \(index) of \(count) to \(destinationName)"
    }

    var detail: String {
        var line = "\(ByteText.short(bytesDone)) of \(ByteText.short(bytesTotal))"
        guard rate > 0, bytesTotal > bytesDone else { return line }
        let seconds = Double(bytesTotal - bytesDone) / rate
        line += " · about \(Self.remaining(seconds)) left at this rate"
        return line
    }

    /// "4 minutes", "under a minute". Never a countdown to the second, which
    /// is a promise about a disk nobody can make.
    static func remaining(_ seconds: Double) -> String {
        if seconds < 60 { return "under a minute" }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return minutes == 1 ? "a minute" : "\(minutes) minutes" }
        let hours = Int((Double(minutes) / 60).rounded())
        return hours == 1 ? "an hour" : "\(hours) hours"
    }
}

/// What happened once it finished or was stopped.
struct OffloadOutcome: Sendable, Equatable {
    struct Failure: Sendable, Equatable {
        let name: String
        let reason: String
    }

    var moved = 0
    var bytes: Int64 = 0
    var destination: String?
    var destinationName = ""
    var diskName = ""
    var failures: [Failure] = []
    var wasStopped = false
    var namesChanged: [String] = []
    var movedPaths: [String] = []

    var headline: String {
        if moved == 0 { return failures.isEmpty ? "Nothing was moved" : "Nothing could be moved" }
        let items = moved == 1 ? "1 item" : "\(moved.formatted()) items"
        return "\(items) copied to \(destinationName) and checked"
    }

    var detail: String {
        var line = moved > 0
            ? "The originals are in the Trash on \(diskName) and still take up space until it "
                + "is emptied."
            : ""
        if wasStopped { line += " Stopped before the rest were copied; they are untouched." }
        if !failures.isEmpty {
            line += failures.count == 1
                ? " One item was kept in place."
                : " \(failures.count) items were kept in place."
        }
        if let first = namesChanged.first {
            line += " A duplicate name was saved as “\(first)”."
            if namesChanged.count > 1 { line += " \(namesChanged.count - 1) more were renamed." }
        }
        return line.trimmingCharacters(in: .whitespaces)
    }
}

@MainActor
extension AppModel {

    /// Copies, checks, and moves the originals to the Trash — in that order,
    /// one item at a time, off the main thread.
    ///
    func runOffload(
        _ items: [Offload.Item],
        from disk: Disk,
        to destination: Disk,
        at target: URL,
        grant: FolderAccess.Grant?
    ) async {
        guard canOffload(from: disk), selectedDisk === disk, disk !== destination, !items.isEmpty,
              disks.contains(where: { $0 === destination }), !destination.isMap,
              !destination.isEjecting, destination.volume.isMounted, !destination.volume.isReadOnly,
              let original = disk.inventory else { return }
        let chosen = review.chosen
        guard items == Offload.prepared(chosen, root: original.rootPath),
              items.allSatisfy({ $0.device == original.deviceID }) else { return }
        let sourceID = disk.scopeID
        let destinationID = destination.scopeID
        await destination.recoveryTask?.value
        guard !Task.isCancelled, disk.scopeID == sourceID, destination.scopeID == destinationID,
              !disk.isEjecting, !destination.isEjecting,
              selectedDisk === disk, offloadRun == nil, chosen == review.chosen else { return }
        let token = diskWork.begin(ScanToken(), on: disk.identity)
        diskWork.begin(token, on: destination.identity)
        offloadToken = token
        offloadOutcome = nil
        offloadRun = OffloadRun(
            index: 1,
            count: items.count,
            bytesTotal: items.reduce(0) { $0 + $1.bytes },
            destinationName: destination.volume.name
        )
        let scoped = target.startAccessingSecurityScopedResource()
        defer {
            if scoped { target.stopAccessingSecurityScopedResource() }
            withExtendedLifetime(grant) {}
            diskWork.end(token, on: disk.identity)
            diskWork.end(token, on: destination.identity)
            offloadRun = nil
            offloadToken = nil
        }

        let transfer = DiskTransfer(
            source: original.deviceID,
            volume: destination.volume,
            folder: target,
            token: token,
            trash: trashDestination
        )
        let outcome = await carry(items, transfer: transfer, from: disk.volume.name)
        if disk.scopeID == sourceID {
            if selectedDisk === disk { offloadOutcome = outcome }
            if !outcome.movedPaths.isEmpty {
                let moved = TrashOutcome(moved: outcome.movedPaths, movedBytes: outcome.bytes)
                await reflectMoves(moved, items: chosen, on: disk)
            }
        }
        guard destination.scopeID == destinationID else { return }
        guard outcome.moved > 0 else {
            if !outcome.failures.isEmpty {
                await refreshDestination(destination, folder: target, items: items)
            }
            return
        }
        destination.receivedNote = "Received \(outcome.moved) item"
            + "\(outcome.moved == 1 ? "" : "s") from \(disk.volume.name) on "
            + Date().formatted(.dateTime.day().month(.wide))
        saveRecords()
        await refreshDestination(destination, folder: target, items: items)
    }

    /// Re-read all affected parents. The refresh will combine missing
    /// directories at the nearest known ancestor without scanning the disk.
    private func refreshDestination(_ disk: Disk, folder: URL, items: [Offload.Item]) async {
        if let index = disk.inventory, disk.includes(index) {
            let root = index.rootPath
            let prefix = root == "/" ? "/" : root + "/"
            let paths = await Self.destinationParents(folder, items: items)
            guard disk.inventory?.rootPath == root, disk.includes(index) else { return }
            for path in paths where path == root || path.hasPrefix(prefix) {
                pendingChanges[disk.identity, default: []].insert(path)
            }
            if pendingChanges[disk.identity]?.isEmpty == false {
                await applyPendingChanges(for: disk.identity, initiatedByUser: true)
            }
        }
        await refreshCapacity(of: disk)
    }

    nonisolated private static func destinationParents(
        _ folder: URL, items: [Offload.Item]
    ) async -> Set<String> {
        var parents = Set<String>()
        for item in items {
            let file = folder.appending(path: item.relativePath, directoryHint: .notDirectory)
            parents.insert(file.deletingLastPathComponent().standardizedFileURL.path)
        }
        return parents
    }

    /// Check only a previously recorded temporary file. The serial handoff
    /// keeps a new transfer from registering a partial file during recovery.
    func scheduleRecovery(on disk: Disk) {
        guard !disk.volume.isEncrypted, disk.volume.isMounted, disk.recoveryTask == nil,
              !diskWork.isWorking(on: disk.identity) else { return }
        let identity = disk.identity
        disk.recoveryTask = Task(priority: .utility) { [weak disk] in
            defer { disk?.recoveryTask = nil }
            guard !Task.isCancelled else { return }
            await ScanThread.run("transfer-recovery", quality: .utility) {
                OffloadJournal.sweepIfNeeded(for: identity)
            }
        }
    }

    func stopOffload() {
        offloadToken?.cancel()
    }

    /// Remembers where things were put on a disk, as a security-scoped
    /// bookmark: the grant is what makes writing there possible at all, and a
    /// bookmark is what makes it survive a relaunch.
    func rememberOffloadFolder(_ url: URL, on disk: Disk) {
        disk.offloadBookmark = FolderAccess.bookmark(for: url)
        saveRecords()
    }

    /// Where the last offload to this disk went, if it can still be reached.
    func offloadFolder(on disk: Disk) -> URL? {
        guard let data = disk.offloadBookmark else { return nil }
        guard let resolved = FolderAccess.resolve(data) else { return nil }
        if let refreshed = resolved.refreshed { disk.offloadBookmark = refreshed }
        return resolved.url
    }

    /// The loop itself: one item at a time, stopping between items.
    ///
    private func carry(
        _ items: [Offload.Item], transfer: DiskTransfer, from name: String
    ) async -> OffloadOutcome {
        var outcome = OffloadOutcome(
            destination: transfer.folder.path, destinationName: transfer.volume.name, diskName: name
        )
        if let error = await transfer.preflight(items) {
            outcome.failures = [.init(name: transfer.volume.name, reason: error)]
            return outcome
        }
        let started = Date()
        var done: Int64 = 0
        for (index, item) in items.enumerated() {
            if transfer.token.isCancelled { outcome.wasStopped = true; break }
            offloadRun?.index = index + 1
            offloadRun?.isChecking = false
            let result = await transfer.move(item) { [weak self, done] bytes in
                Task { @MainActor [weak self] in
                    guard let self, self.offloadToken === transfer.token, var run = self.offloadRun,
                          run.index == index + 1, run.bytesDone < done + bytes else { return }
                    run.bytesDone = done + bytes
                    run.isChecking = bytes >= item.bytes
                    self.offloadRun = run
                }
            }
            done += item.bytes
            offloadRun?.bytesDone = done
            let elapsed = Date().timeIntervalSince(started)
            offloadRun?.rate = elapsed > 0 ? Double(done) / elapsed : 0
            let name = (item.path as NSString).lastPathComponent
            switch result {
            case .moved(let path), .renamed(let path):
                outcome.moved += 1
                outcome.bytes += item.bytes
                outcome.movedPaths.append(item.path)
                let actual = (path as NSString).lastPathComponent
                if actual != name { outcome.namesChanged.append(actual) }
            case .failed(let reason):
                if transfer.token.isCancelled {
                    outcome.wasStopped = true
                    if reason == "stopped" { return outcome }
                }
                outcome.failures.append(.init(name: name, reason: reason))
            }
        }
        return outcome
    }
}
