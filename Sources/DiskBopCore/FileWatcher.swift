//
//  FileWatcher.swift
//  DiskBopCore
//

import CoreServices
import Foundation

/// What the filesystem said changed.
public struct FileChanges: Sendable {
    public var directories: [String]
    /// The stream lost events, or was told the change was too broad to name.
    /// A directory list is then a hint and not a complete account, so the
    /// whole scope has to be reconciled rather than patched.
    public var needsFullReconciliation: Bool

    public init(directories: [String], needsFullReconciliation: Bool) {
        self.directories = directories
        self.needsFullReconciliation = needsFullReconciliation
    }
}

/// Watches authorised folders for changes.
///
/// FSEvents is a signal that something under a path changed, not a log of what
/// changed. DiskBop treats it that way: an event marks a directory dirty and a
/// re-read of that directory decides what actually happened. Nothing turns a
/// notification straight into a size delta, because a dropped or coalesced
/// event would then quietly corrupt every total above it.
public final class FileWatcher {

    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "info.neuroo.DiskBop.events", qos: .utility)
    private let handler: @Sendable (FileChanges) -> Void

    /// Events are coalesced by the system for this long before waking us. A
    /// second is short enough that a change feels noticed and long enough that
    /// unpacking an archive is one wake-up rather than ten thousand.
    private static let latency: CFTimeInterval = 1.0

    public init?(paths: [String], handler: @escaping @Sendable (FileChanges) -> Void) {
        guard !paths.isEmpty else { return nil }
        self.handler = handler

        // Retained, with the matching release, because the stream outlives the
        // reference that created it: stopping a queue-scheduled stream does not
        // wait for callbacks already queued, so an unowned pointer here means a
        // callback can run against a freed watcher.
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passRetained(self).toOpaque(),
            retain: { info in
                guard let info else { return nil }
                _ = Unmanaged<FileWatcher>.fromOpaque(info).retain()
                return info
            },
            release: { info in
                guard let info else { return }
                Unmanaged<FileWatcher>.fromOpaque(info).release()
            },
            copyDescription: nil
        )
        let flags = UInt32(
            kFSEventStreamCreateFlagUseCFTypes
                | kFSEventStreamCreateFlagNoDefer
                | kFSEventStreamCreateFlagWatchRoot
        )
        let created = FSEventStreamCreate(
            kCFAllocatorDefault,
            { _, info, count, paths, flags, _ in
                guard let info else { return }
                let watcher = Unmanaged<FileWatcher>.fromOpaque(info).takeUnretainedValue()
                watcher.deliver(count: count, paths: paths, flags: flags)
            },
            &context,
            paths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            Self.latency,
            flags
        )
        guard let stream = created else {
            // The context's retain never ran, so the one taken above has to be
            // handed back or the watcher leaks.
            Unmanaged.passUnretained(self).release()
            return nil
        }

        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    public func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    private func deliver(
        count: Int,
        paths: UnsafeMutableRawPointer,
        flags: UnsafePointer<FSEventStreamEventFlags>
    ) {
        guard let names = unsafeBitCast(paths, to: NSArray.self) as? [String] else { return }
        var changed: [String] = []
        var mustReconcile = false

        for (index, path) in names.enumerated() where index < count {
            let flag = Int(flags[index])
            // Any of these means the event does not describe what happened:
            // too many changes to name, the stream fell behind, or the watched
            // root itself moved. A re-read of one directory would then be a
            // guess, so the whole scope is reconciled instead.
            if flag & kFSEventStreamEventFlagMustScanSubDirs != 0
                || flag & kFSEventStreamEventFlagUserDropped != 0
                || flag & kFSEventStreamEventFlagKernelDropped != 0
                || flag & kFSEventStreamEventFlagRootChanged != 0
                || flag & kFSEventStreamEventFlagMount != 0
                || flag & kFSEventStreamEventFlagUnmount != 0 {
                mustReconcile = true
            }
            changed.append(path)
        }
        guard !changed.isEmpty || mustReconcile else { return }
        handler(FileChanges(directories: changed, needsFullReconciliation: mustReconcile))
    }
}
