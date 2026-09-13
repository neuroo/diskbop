//
//  TrashService.swift
//  DiskBop
//

import AppKit
import Darwin
import Foundation
import DiskBopCore

struct TrashOutcome: Sendable {
    struct Failure: Sendable, Identifiable {
        let name: String
        let path: String
        let reason: String
        var id: String { path }
    }

    var moved: [String] = []
    var failures: [Failure] = []
    /// What the moved items occupied. Deliberately not called reclaimed space:
    /// items in the Trash still take up room until it is emptied.
    var movedBytes: Int64 = 0

    var isCompleteSuccess: Bool { failures.isEmpty && !moved.isEmpty }

    var headline: String {
        let count = moved.count
        if failures.isEmpty {
            return count == 1 ? "1 item moved to Trash" : "\(count) items moved to Trash"
        }
        if moved.isEmpty {
            return failures.count == 1 ? "The item couldn't be moved" : "No items could be moved"
        }
        return "\(count) moved. \(failures.count) couldn't be moved."
    }
}

/// Moves chosen items to the Trash, after checking they are still what was
/// chosen.
///
/// Two rules that are not negotiable. Nothing is ever deleted — `trashItem` is
/// the only call made, so everything stays recoverable in the Trash. And every
/// item is re-checked against the identity it had when it was chosen, because
/// an index is a picture of a moment and a path can be pointing at something
/// else by the time someone presses the button.
enum TrashService {

    static func move(_ items: [ReviewSelection.Item]) async -> TrashOutcome {
        await withCheckedContinuation { continuation in
            let thread = Thread { continuation.resume(returning: perform(items)) }
            thread.name = "info.neuroo.DiskBop.trash"
            thread.qualityOfService = .userInitiated
            thread.start()
        }
    }

    private static func perform(_ items: [ReviewSelection.Item]) -> TrashOutcome {
        var outcome = TrashOutcome()
        for item in items {
            switch verify(item) {
            case .failure(let reason):
                outcome.failures.append(
                    TrashOutcome.Failure(name: item.name, path: item.path, reason: reason)
                )
            case .success:
                do {
                    try FileManager.default.trashItem(
                        at: URL(filePath: item.path), resultingItemURL: nil
                    )
                    outcome.moved.append(item.path)
                    outcome.movedBytes += item.allocated
                } catch {
                    outcome.failures.append(TrashOutcome.Failure(
                        name: item.name,
                        path: item.path,
                        reason: (error as NSError).localizedDescription
                    ))
                }
            }
        }
        return outcome
    }

    /// The one call that moves anything, for callers that have already done
    /// their own identity check — the offload, which checked immediately
    /// before copying and again immediately before this.
    static func trash(_ url: URL) throws {
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    private enum Verification {
        case success
        case failure(String)
    }

    /// A file id alone is not enough: macOS reuses them, so a check that only
    /// compared identities could pass for a completely different file that
    /// happened to inherit the number. The path has to still be there, and the
    /// identity at that path has to still match.
    private static func verify(_ item: ReviewSelection.Item) -> Verification {
        var info = stat()
        guard lstat(item.path, &info) == 0 else {
            return .failure("It's no longer there.")
        }
        if item.fileID != 0, info.st_ino != item.fileID {
            return .failure("A different file is at this location now.")
        }
        let isDirectory = (info.st_mode & S_IFMT) == S_IFDIR
        guard isDirectory == item.isDirectory else {
            return .failure("What's at this location has changed.")
        }
        if !isDirectory {
            if info.st_size != item.logical {
                return .failure("It has changed since it was checked.")
            }
            // Size alone misses a file rewritten in place to the same length,
            // which is exactly what saving over a document does.
            if item.modified != Inventory.unknownDate,
               Inventory.referenceSeconds(fromUnix: Int64(info.st_mtimespec.tv_sec)) != item.modified {
                return .failure("It has changed since it was checked.")
            }
        }
        return .success
    }

    static func openTrash() {
        guard let url = try? FileManager.default.url(
            for: .trashDirectory, in: .userDomainMask, appropriateFor: nil, create: false
        ) else { return }
        NSWorkspace.shared.open(url)
    }

    static func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
    }
}
