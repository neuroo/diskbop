//
//  IndexReload.swift
//  DiskBopCore
//

/// A status write and its index can produce many notifications for one change.
/// Each pass reads the latest state. Keep at most one follow-up during I/O.
@MainActor
package final class IndexReload {
    private let read: @MainActor () async -> Void
    private var paused = false
    package private(set) var isPending = false
    package private(set) var task: Task<Void, Never>?

    package init(read: @escaping @MainActor () async -> Void) {
        self.read = read
    }

    package func request() {
        isPending = true
        startIfNeeded()
    }

    package func setPaused(_ value: Bool) {
        paused = value
        if paused {
            if let task, !task.isCancelled {
                isPending = true
                task.cancel()
            }
        } else {
            startIfNeeded()
        }
    }

    package func stop() {
        isPending = false
        task?.cancel()
    }

    private func startIfNeeded() {
        guard isPending, task == nil, !paused else { return }
        task = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            // Cancellation cannot interrupt a mapped file read. Keep ownership
            // until it returns, even if pressure has already subsided.
            defer {
                task = nil
                startIfNeeded()
            }
            while isPending, !Task.isCancelled, !paused {
                isPending = false
                await read()
            }
        }
    }
}
