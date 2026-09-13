//
//  ScanThread.swift
//  DiskBopCore
//

import Foundation

/// Runs blocking index work on a thread of its own.
///
/// **Not `Task.detached`.** The scanner blocks all the way down: the assembler
/// waits on the workers and the workers wait on the filesystem, so handing a
/// scan to the cooperative pool parks one of Swift concurrency's few threads
/// for the length of it and starves everything else in the process.
///
/// The app and the agent both need this and each had written it out, differing
/// only in a thread-name prefix and a default priority — which is two places
/// for a stack size to drift, in the one piece of code where getting it wrong
/// means a crash rather than a slow answer.
public enum ScanThread {

    /// 512 KB, which is generous for a walk whose own recursion is an explicit
    /// frontier rather than the call stack.
    private static let stackSize = 512 * 1024

    /// Starts `body` on a named thread and returns immediately.
    public static func start(
        _ name: String,
        quality: QualityOfService = .utility,
        _ body: @escaping @Sendable () -> Void
    ) {
        let thread = Thread(block: body)
        thread.name = "info.neuroo.DiskBop.\(name)"
        thread.qualityOfService = quality
        thread.stackSize = stackSize
        thread.start()
    }

    /// Runs `body` on a thread of its own and waits for its answer.
    public static func run<T: Sendable>(
        _ name: String,
        quality: QualityOfService = .utility,
        _ body: @escaping @Sendable () -> T
    ) async -> T {
        await withCheckedContinuation { continuation in
            start(name, quality: quality) { continuation.resume(returning: body()) }
        }
    }
}
