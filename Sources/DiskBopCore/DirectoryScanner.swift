//
//  DirectoryScanner.swift
//  DiskBopCore
//

import Darwin
import Foundation

/// Reads a directory tree into an `Inventory`.
///
/// The whole design exists to make the second visit to a disk instant and the
/// first one as close to the media's limit as a userspace program gets:
///
/// - One `getattrlistbulk` call returns hundreds of entries **with** their
///   sizes, dates and identities. The obvious alternative, `readdir` plus a
///   `stat` per entry, is one syscall per file.
/// - Subdirectories are opened with `openat` from their parent's descriptor,
///   so no path is ever built or re-walked.
/// - Names go into a packed byte blob; nothing allocates per entry.
/// - Reading runs on dedicated threads because it blocks, and assembling runs
///   on one thread because it does not.
public enum DirectoryScanner {

    public static let engineName = "bulk"

    /// Scans `root`, which must be a directory the process can open.
    ///
    /// Runs on the calling thread until the tree is finished or cancelled. The
    /// caller decides where that is; nothing here touches the main thread.
    public static func scan(
        root: URL,
        options: ScanOptions = ScanOptions(),
        token: ScanToken = ScanToken(),
        progress: (@Sendable (ScanProgress) -> Void)? = nil
    ) -> Result<ScanResult, ScanFailure> {
        let started = DispatchTime.now()
        let path = root.path(percentEncoded: false)

        let rootHandle: DirectoryHandle
        switch DirectoryHandle.open(path: path) {
        case .success(let handle): rootHandle = handle
        case .failure(let failure): return .failure(ScanFailure(path: path, errorCode: failure.code))
        }
        let rootDevice = rootHandle.deviceID ?? 0

        let storage = InventoryStorage()
        storage.reserve(4096)
        storage.appendRoot(name: root.lastPathComponent.isEmpty ? path : root.lastPathComponent)

        let pipeline = ScanPipeline()
        pipeline.seed(PendingDirectory(location: .opened(rootHandle), node: 0, insidePackage: false))

        let workers = spawnWorkers(
            count: options.workerCount,
            pipeline: pipeline,
            options: options,
            rootDevice: rootDevice,
            token: token
        )

        let assembly = assemble(
            pipeline: pipeline,
            storage: storage,
            options: options,
            token: token,
            progress: progress
        )
        for worker in workers { worker.join() }

        var statistics = workers.reduce(into: ScanStatistics()) { total, worker in
            total.directories += worker.statistics.directories
            total.bulkCalls += worker.statistics.bulkCalls
        }
        statistics.entries = storage.count - 1
        statistics.workerCount = options.workerCount
        statistics.engine = engineName
        statistics.duration = Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1e9

        return .success(ScanResult(
            inventory: Inventory.finished(
                storage, root: root, deviceID: rootDevice, stoppedEarly: assembly.reachedEntryLimit
            ),
            statistics: statistics,
            wasCancelled: token.isCancelled,
            reachedEntryLimit: assembly.reachedEntryLimit
        ))
    }

    // MARK: - Assembly

    private struct Assembly {
        var reachedEntryLimit = false
    }

    /// The single thread that owns the inventory. It appends what the workers
    /// read, numbers the subdirectories they found, and hands those back as
    /// work — which is what guarantees a child is numbered after its parent
    /// and lets the rollup be one backward pass.
    private static func assemble(
        pipeline: ScanPipeline,
        storage: InventoryStorage,
        options: ScanOptions,
        token: ScanToken,
        progress: (@Sendable (ScanProgress) -> Void)?
    ) -> Assembly {
        var assembly = Assembly()
        var lastReport = DispatchTime.now()
        var lastDirectory = ""

        while let batches = pipeline.takeResults() {
            var discovered: [PendingDirectory] = []
            for batch in batches {
                guard let handle = batch.handle else {
                    _ = storage.append(batch)
                    continue
                }
                if storage.count >= options.maximumEntries {
                    assembly.reachedEntryLimit = true
                    token.cancel()
                    pipeline.cancel()
                    break
                }
                for node in storage.append(batch) {
                    let insidePackage = batch.insidePackage
                        || storage.flags[Int(node)] & Inventory.Flags.package.rawValue != 0
                    discovered.append(PendingDirectory(
                        location: .child(parent: handle, name: storage.cName(of: Int(node))),
                        node: node,
                        insidePackage: insidePackage
                    ))
                }
                if !batch.entries.isEmpty {
                    lastDirectory = storage.name(of: Int(batch.node))
                }
            }
            pipeline.finishAssembling(pushing: discovered)

            if let progress {
                let now = DispatchTime.now()
                let elapsed = now.uptimeNanoseconds - lastReport.uptimeNanoseconds
                // Eight reports a second is enough to look alive and few
                // enough that the UI never becomes the bottleneck.
                if elapsed > 125_000_000 {
                    lastReport = now
                    progress(ScanProgress(
                        entries: storage.count - 1,
                        directories: storage.directoryCount,
                        allocatedBytes: storage.allocatedSoFar,
                        currentDirectory: lastDirectory
                    ))
                }
            }
        }
        return assembly
    }

    // MARK: - Workers

    private final class Worker: @unchecked Sendable {
        var statistics = ScanStatistics()
        private var thread: Thread?
        private let done = DispatchSemaphore(value: 0)

        func start(
            quality: QualityOfService,
            _ body: @escaping @Sendable (Worker) -> Void
        ) {
            let thread = Thread { [self] in
                body(self)
                done.signal()
            }
            thread.name = "info.neuroo.DiskBop.scan"
            // Reading directories is blocking work, so it gets its own threads
            // rather than occupying the cooperative pool that the rest of the
            // app's concurrency runs on. Work nobody asked for runs lower
            // still, so keeping an index current never competes with the
            // person using the Mac.
            thread.qualityOfService = quality
            thread.stackSize = 512 * 1024
            self.thread = thread
            thread.start()
        }

        func join() { done.wait() }
    }

    private static func spawnWorkers(
        count: Int,
        pipeline: ScanPipeline,
        options: ScanOptions,
        rootDevice: Int32,
        token: ScanToken
    ) -> [Worker] {
        let quality: QualityOfService = options.isPassive ? .background : .utility
        return (0..<count).map { _ in
            let worker = Worker()
            worker.start(quality: quality) { worker in
                let reader = DirectoryReader(options: options, rootDevice: rootDevice, token: token)
                defer { reader.release() }
                var buffers = ScanBuffers()

                while let pending = pipeline.takeWork() {
                    if token.isCancelled {
                        pipeline.deliver(DirectoryBatch(
                            node: pending.node,
                            insidePackage: pending.insidePackage,
                            handle: nil,
                            nameBytes: [],
                            entries: [],
                            errorCode: ECANCELED
                        ))
                        continue
                    }
                    buffers.reset()
                    pipeline.deliver(reader.read(
                        pending, into: &buffers, statistics: &worker.statistics
                    ))
                }
            }
            return worker
        }
    }

    static func append(
        _ entry: DirectoryEntry,
        to entries: inout ContiguousArray<ScannedEntry>,
        names: inout ContiguousArray<UInt8>,
        includeHidden: Bool
    ) {
        let isHidden = entry.name.first == UInt8(ascii: ".") || entry.flags & UInt32(UF_HIDDEN) != 0
        guard includeHidden || !isHidden else { return }

        var flags = Inventory.Flags()
        var kind = FileKind.other
        if entry.isDirectory {
            flags.insert(.directory)
            if FileKindTable.isPackage(directoryUTF8: entry.name) { flags.insert(.package) }
        } else if entry.isSymbolicLink {
            // A link is a name for something counted where it actually lives.
            // Its own `st_size` is the length of the path it holds, which is
            // not file data and must not be added to a folder's total.
            flags.insert(.symbolicLink)
        } else {
            kind = FileKindTable.kind(forUTF8: entry.name)
        }
        if entry.isDataless { flags.insert(.dataless) }
        if entry.isHardLinked { flags.insert(.hardLinked) }
        if isHidden { flags.insert(.hidden) }

        let offset = UInt32(names.count)
        names.append(contentsOf: entry.name)
        entries.append(ScannedEntry(
            nameOffset: offset,
            nameLength: UInt16(min(entry.name.count, Int(UInt16.max))),
            flags: flags.rawValue,
            kind: kind.rawValue,
            fileID: entry.hasFileID ? entry.fileID : 0,
            logicalSize: flags.contains(.symbolicLink) ? 0 : entry.logicalSize,
            // A cloud placeholder occupies nothing here however large the file
            // is, and saying otherwise would promise space that is not there.
            allocatedSize: flags.contains(.symbolicLink) || entry.isDataless ? 0 : entry.allocatedSize,
            modified: entry.hasModified
                ? Inventory.referenceSeconds(fromUnix: entry.modifiedSeconds)
                : Inventory.unknownDate,
            // A file that owns its own bytes reports itself, and carries
            // nothing here. Only a copy — whose bytes belong to another file
            // id — is worth remembering, and there are very few of those.
            cloneID: entry.cloneID != 0 && entry.cloneID != entry.fileID ? entry.cloneID : 0
        ))
    }
}

/// The scanned location could not be opened at all.
public struct ScanFailure: Error, Sendable, Equatable {
    public let path: String
    public let errorCode: Int32
    public var reason: String { String(cString: strerror(errorCode)) }
    public var isPermissionDenied: Bool { errorCode == EPERM || errorCode == EACCES }
}
