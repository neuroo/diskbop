//
//  ScanPipeline.swift
//  DiskBopCore
//

import Foundation

/// A directory waiting to be read.
struct PendingDirectory: Sendable {
    enum Location: Sendable {
        case opened(DirectoryHandle)
        /// Opened by the worker, relative to a parent it keeps alive.
        case child(parent: DirectoryHandle, name: ContiguousArray<CChar>)
    }

    let location: Location
    let node: Int32
    let insidePackage: Bool
}

/// The hand-off between the threads that read directories and the single
/// thread that assembles what they read.
///
/// Reading is what blocks — a directory on a spinning disk can take
/// milliseconds — so it runs on dedicated threads, several of them where the
/// media can serve several at once. Assembling is pure memory work and stays
/// on one thread, which is what lets the inventory be written without a lock
/// and lets a child always be numbered after its parent.
///
/// The frontier is last-in first-out on purpose: depth-first keeps the working
/// set to one branch, so the directory entries a worker needs are still in the
/// filesystem's cache and the open descriptors stay proportional to depth.
final class ScanPipeline: @unchecked Sendable {

    private let condition = NSCondition()
    private var frontier: [PendingDirectory] = []
    private var results: [DirectoryBatch] = []
    private var activeWorkers = 0
    private var assembling = false
    private var cancelled = false
    private var finished = false

    /// Backpressure. Workers ahead of the assembler by more than this stop
    /// reading, which bounds how much of the tree is in flight at once.
    private let resultLimit: Int

    init(resultLimit: Int = 64) {
        self.resultLimit = resultLimit
    }

    func seed(_ directory: PendingDirectory) {
        condition.lock()
        frontier.append(directory)
        condition.broadcast()
        condition.unlock()
    }

    func cancel() {
        condition.lock()
        cancelled = true
        condition.broadcast()
        condition.unlock()
    }

    /// Everything is done when no directory is waiting, no worker is reading,
    /// and nothing already read is still to be assembled. Any one of those
    /// three alone would end the scan early.
    private var isDrained: Bool {
        frontier.isEmpty && activeWorkers == 0 && results.isEmpty && !assembling
    }

    /// `nil` when the scan is over or cancelled.
    func takeWork() -> PendingDirectory? {
        condition.lock()
        defer { condition.unlock() }
        while true {
            if cancelled || finished { return nil }
            if let directory = frontier.popLast() {
                activeWorkers += 1
                return directory
            }
            if isDrained {
                finished = true
                condition.broadcast()
                return nil
            }
            condition.wait()
        }
    }

    func deliver(_ batch: DirectoryBatch) {
        condition.lock()
        while results.count >= resultLimit && !cancelled {
            condition.wait()
        }
        results.append(batch)
        activeWorkers -= 1
        condition.broadcast()
        condition.unlock()
    }

    /// Everything read since the last call. Batched rather than one at a time
    /// so the assembler takes the lock once per wave instead of once per
    /// directory.
    func takeResults() -> [DirectoryBatch]? {
        condition.lock()
        defer { condition.unlock() }
        while true {
            if cancelled || finished { return nil }
            if !results.isEmpty {
                assembling = true
                let batches = results
                results.removeAll(keepingCapacity: true)
                condition.broadcast()
                return batches
            }
            if isDrained {
                finished = true
                condition.broadcast()
                return nil
            }
            condition.wait()
        }
    }

    func finishAssembling(pushing directories: [PendingDirectory]) {
        condition.lock()
        frontier.append(contentsOf: directories)
        assembling = false
        condition.broadcast()
        condition.unlock()
    }
}
