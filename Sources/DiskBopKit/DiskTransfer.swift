//
//  DiskTransfer.swift
//  DiskBopKit
//

import Foundation
import DiskBopCore

extension Offload {
    static func prepared(_ selected: [ReviewSelection.Item], root: String) -> [Item] {
        let prefix = root == "/" ? root : root + "/"
        var result: [Item] = []
        for item in selected {
            guard item.node > 0, !item.isCloudOnly, !item.needsLocalFile,
                  item.path.hasPrefix(prefix), item.path != root else { return [] }
            result.append(Item(
                path: item.path,
                relativePath: String(item.path.dropFirst(prefix.count)),
                bytes: item.logical,
                fileID: item.fileID,
                modified: item.modified,
                isDirectory: item.isDirectory,
                device: item.deviceID
            ))
        }
        return result
    }
}

struct DiskTransfer: Sendable {
    let source: Int32
    let volume: DiscoveredVolume
    let folder: URL
    let token: ScanToken
    let trash: TrashService.Destination

    private var validTarget: Bool {
        guard let status = try? Offload.Stamp(folder), status.directory, status.volume != source,
              !volume.isReadOnly, FolderAccess.belongs(folder, to: volume) else { return false }
        if volume.identity.isStable && !volume.isRoot {
            guard let uuid = try? folder.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
            else { return false }
            return volume.identity == VolumeIdentity(uuid: uuid)
        }
        return true
    }

    /// Accessing a slow or sleeping disk should never block the window.
    func preflight(_ items: [Offload.Item]) async -> String? {
        await ScanThread.run("transfer-check", quality: .userInitiated) {
            guard validTarget else { return "Choose a writable folder on \(volume.name)." }
            do {
                try Offload.check(items, into: folder)
                for item in items {
                    if token.isCancelled { return "Stopped before copying." }
                    let source = try Offload.Stamp(URL(filePath: item.path, directoryHint: .notDirectory))
                    guard source.matches(item) else { return "A selected item has changed. Check it again." }
                }
            } catch Offload.Failure.notEnoughRoom(let needs, let has) {
                return "\(ByteText.short(has)) free. These items need \(ByteText.short(needs))."
            } catch Offload.Failure.destinationInsideSource {
                return "That folder is inside an item you chose to move."
            } catch {
                return "Couldn’t check the files. Check the selection and destination."
            }
            return nil
        }
    }

    func move(
        _ item: Offload.Item, progress: @escaping @Sendable (Int64) -> Void
    ) async -> Offload.Outcome {
        await ScanThread.run("transfer", quality: .userInitiated) {
            guard validTarget else { return .failed(reason: "the destination disk changed") }
            let journal = OffloadJournal(disk: volume.identity, persistent: !volume.isEncrypted)
            let meter = ProgressMeter(total: item.bytes, report: progress)
            return Offload.move(
                item,
                into: folder,
                isCancelled: { token.isCancelled },
                onProgress: { meter.advance($0) },
                journal: journal,
                trash: { url in
                    guard !token.isCancelled, validTarget else { throw Offload.Problem.stopped }
                    try trash(url)
                }
            )
        }
    }
}

/// One meter per file. Only the dedicated transfer thread advances it.
private final class ProgressMeter: @unchecked Sendable {
    let total: Int64
    let report: @Sendable (Int64) -> Void
    private var bytes: Int64 = 0
    private var last: UInt64 = 0

    init(total: Int64, report: @escaping @Sendable (Int64) -> Void) {
        self.total = total
        self.report = report
    }

    func advance(_ count: Int64) {
        bytes += count
        let now = DispatchTime.now().uptimeNanoseconds
        if bytes >= total || now - last >= 100_000_000 {
            last = now
            report(bytes)
        }
    }
}
