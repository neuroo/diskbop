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
        return line.trimmingCharacters(in: .whitespaces)
    }
}

@MainActor
extension AppModel {

    /// Copies, checks, and moves the originals to the Trash — in that order,
    /// one item at a time, off the main thread.
    ///
    /// Stopping finishes the item in flight and leaves the rest untouched,
    /// which is the only stop that can be honest about what it did.
    func runOffload(
        _ items: [Offload.Item],
        from disk: Disk,
        to destination: Disk,
        at target: URL,
        grant: FolderAccess.Grant?
    ) async {
        guard offloadRun == nil else { return }
        let total = items.reduce(0) { $0 + $1.bytes }
        offloadRun = OffloadRun(
            index: 1,
            count: items.count,
            bytesTotal: total,
            destinationName: destination.volume.name
        )
        let token = ScanToken()
        offloadToken = token

        var outcome = OffloadOutcome(
            destination: target.path(percentEncoded: false),
            destinationName: destination.volume.name,
            diskName: disk.volume.name
        )
        let journal = OffloadJournal(destination: target, disk: destination.identity)
        journal.begin()
        let started = Date()

        outcome = await carry(items, into: target, outcome: outcome, started: started)

        journal.finish()
        offloadRun = nil
        offloadOutcome = outcome
        review.clear()
        _ = grant

        // The destination knows about its new files immediately, so twins,
        // the Drawer's "What's on it" and its label are right straight away.
        if outcome.moved > 0 {
            destination.receivedNote = "Received \(outcome.moved) item"
                + "\(outcome.moved == 1 ? "" : "s") from \(disk.volume.name) on "
                + Date().formatted(.dateTime.day().month(.wide))
            saveRecords()
            if destination.accessURL != nil { await scan(destination) }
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
    /// Stopping between items rather than inside one is what makes the outcome
    /// truthful — an item is copied, checked and trashed, or it is untouched.
    private func carry(
        _ items: [Offload.Item],
        into target: URL,
        outcome: OffloadOutcome,
        started: Date
    ) async -> OffloadOutcome {
        var outcome = outcome
        var done: Int64 = 0
        let token = offloadToken ?? ScanToken()
        for (index, item) in items.enumerated() {
            if token.isCancelled {
                outcome.wasStopped = true
                break
            }
            offloadRun?.index = index + 1
            offloadRun?.isChecking = false

            let scoped = target.startAccessingSecurityScopedResource()
            let alreadyDone = done
            let result = await Task.detached(priority: .userInitiated) {
                Offload.move(
                    item,
                    into: target,
                    // The one that was in progress stops too, and takes its
                    // part file with it. `Offload.move` has always known how
                    // to do this; nothing ever told it to.
                    isCancelled: { token.isCancelled },
                    // The bar moves inside a big file, not once per file: a
                    // forty-gigabyte event is four bars otherwise.
                    onProgress: { chunk in
                        Task { @MainActor [weak self] in
                            guard let self, var run = offloadRun else { return }
                            run.bytesDone += chunk
                            // Once its bytes are across, what is left is the
                            // read-back — which is half the time and deserves
                            // to be named rather than looking like a stall.
                            run.isChecking = run.bytesDone >= alreadyDone + item.bytes
                            offloadRun = run
                        }
                    }
                ,
                    trash: { url in try TrashService.trash(url) }
                )
            }.value
            if scoped { target.stopAccessingSecurityScopedResource() }

            done = alreadyDone + item.bytes
            offloadRun?.bytesDone = done
            let elapsed = Date().timeIntervalSince(started)
            offloadRun?.rate = elapsed > 0 ? Double(done) / elapsed : 0

            switch result {
            case .moved, .renamed:
                outcome.moved += 1
                outcome.bytes += item.bytes
            case .failed(let reason):
                // Somebody pressing Stop is not a file that failed. It was
                // left where it was, which is what stopping means.
                guard !token.isCancelled else {
                    outcome.wasStopped = true
                    return outcome
                }
                outcome.failures.append(OffloadOutcome.Failure(
                    name: (item.path as NSString).lastPathComponent,
                    reason: reason
                ))
            }
        }
        return outcome
    }
}

/// A note of what a copy was in the middle of.
///
/// A destination unplugged mid-copy leaves a `.part` file behind. The journal
/// says which folder to sweep the next time that disk turns up, so nobody ever
/// finds a stray half-file of their own holiday.
struct OffloadJournal {
    let destination: URL
    let disk: VolumeIdentity

    private var file: URL? {
        AppSupport.operationFile(for: disk.rawValue, creating: true)
    }

    func begin() {
        guard let file else { return }
        let record = ["destination": destination.path(percentEncoded: false)]
        try? JSONEncoder().encode(record).write(to: file, options: .atomic)
    }

    func finish() {
        guard let file else { return }
        try? FileManager.default.removeItem(at: file)
        sweep()
    }

    /// Removes the temporary files of a copy that never finished.
    ///
    /// Hidden files are exactly what it is looking for: a part file is called
    /// `.diskbop-<name>.part`, so skipping them — which is the enumerator's
    /// usual courtesy — made this walk incapable of finding the one thing it
    /// exists to find.
    func sweep() {
        let manager = FileManager.default
        guard let walker = manager.enumerator(
            at: destination,
            includingPropertiesForKeys: nil,
            options: []
        ) else { return }
        for case let url as URL in walker
        where url.lastPathComponent.hasPrefix(".diskbop-")
            && url.pathExtension == "part" {
            try? manager.removeItem(at: url)
        }
    }

    /// Called when a disk connects: anything a stopped copy left behind goes.
    static func sweepIfNeeded(for identity: VolumeIdentity) {
        guard let file = AppSupport.operationFile(for: identity.rawValue),
              let data = try? Data(contentsOf: file),
              let record = try? JSONDecoder().decode([String: String].self, from: data),
              let path = record["destination"] else { return }
        Self(destination: URL(filePath: path), disk: identity).finish()
    }
}
