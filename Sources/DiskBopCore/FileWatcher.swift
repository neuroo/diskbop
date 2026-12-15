//
//  FileWatcher.swift
//  DiskBopCore
//

import CoreServices
import Foundation

/// What the filesystem said changed.
public struct FileChanges: Sendable {
    public var directories: [String]
    var historyDone = false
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
    /// The stream retains just the callback. Retaining its owner here would
    /// form a cycle, and abandoning the last watcher would never stop it.
    private final class Callback {
        let handler: @Sendable (FileChanges) -> Void

        let mapping: EventPath?
        let relative: Bool

        init(_ handler: @escaping @Sendable (FileChanges) -> Void, mapping: EventPath?, relative: Bool) {
            self.mapping = mapping
            self.relative = relative
            self.handler = handler
        }
    }

    /// Events are coalesced by the system for this long before waking us. A
    /// second is short enough that a change feels noticed and long enough that
    /// unpacking an archive is one wake-up rather than ten thousand.
    private static let latency: CFTimeInterval = 1.0

    public convenience init?(paths: [String], handler: @escaping @Sendable (FileChanges) -> Void) {
        let mapping = paths.count == 1 ? paths.first.map(EventPath.init) : nil
        self.init(
            paths: mapping.map { [$0.physical] } ?? paths,
            device: nil,
            since: FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            mapping: mapping,
            handler: handler
        )
    }

    init?(
        paths: [String],
        device: Int32?,
        since: UInt64,
        mapping: EventPath?,
        handler: @escaping @Sendable (FileChanges) -> Void
    ) {
        guard !paths.isEmpty else { return nil }
        let callback = Callback(handler, mapping: mapping, relative: device != nil)
        defer { withExtendedLifetime(callback) {} }
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(callback).toOpaque(),
            retain: { info in
                guard let info else { return nil }
                _ = Unmanaged<Callback>.fromOpaque(info).retain()
                return info
            },
            release: { info in
                guard let info else { return }
                Unmanaged<Callback>.fromOpaque(info).release()
            },
            copyDescription: nil
        )
        let flags = UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        let deliver: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let callback = Unmanaged<Callback>.fromOpaque(info).takeUnretainedValue()
            // C callbacks cannot capture the dynamic Self type.
            // swiftlint:disable:next prefer_self_in_static_references
            FileWatcher.deliver(count: count, paths: paths, flags: flags, callback: callback)
        }
        let created: FSEventStreamRef?
        if let device {
            created = FSEventStreamCreateRelativeToDevice(
                kCFAllocatorDefault,
                deliver,
                &context,
                device,
                paths as CFArray,
                since,
                0.1,
                flags | UInt32(kFSEventStreamCreateFlagFullHistory)
            )
        } else {
            created = FSEventStreamCreate(
                kCFAllocatorDefault,
                deliver,
                &context,
                paths as CFArray,
                since,
                Self.latency,
                flags | UInt32(kFSEventStreamCreateFlagWatchRoot)
            )
        }
        guard let stream = created else { return nil }
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
        self.stream = stream
    }

    deinit { stop() }

    public func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    static func requiresRescan(flags: Int, path: String?, root: String?) -> Bool {
        let dropped = kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
            | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagRootChanged
            | kFSEventStreamEventFlagEventIdsWrapped
        if flags & dropped != 0 { return true }
        let mount = kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount
        return flags & mount != 0 && (path == nil || root == nil || path == root)
    }

    private static func deliver(
        count: Int,
        paths: UnsafeMutableRawPointer,
        flags: UnsafePointer<FSEventStreamEventFlags>,
        callback: Callback
    ) {
        guard let names = unsafeBitCast(paths, to: NSArray.self) as? [String] else { return }
        var changed: [String] = []
        var mustReconcile = false
        var finished = false
        for (index, path) in names.enumerated() where index < count {
            if changed.count >= IndexUpkeep.pendingLimit {
                mustReconcile = true
                changed = []
                break
            }
            let flag = Int(flags[index])
            let mapped = callback.mapping?.path(path, relative: callback.relative)
            let root = callback.mapping?.granted
            if requiresRescan(flags: flag, path: mapped, root: root) { mustReconcile = true }
            if flag & (kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount) != 0,
               let mapped, let root, mapped != root {
                // A mount point inside this scope belongs to another disk.
                // Re-read the parent so an uncovered folder reappears.
                changed.append((mapped as NSString).deletingLastPathComponent)
                continue
            }
            if flag & kFSEventStreamEventFlagHistoryDone != 0 {
                finished = true
            } else if callback.mapping != nil {
                if let mapped { changed.append(mapped) }
            } else {
                changed.append(path)
            }
        }
        guard !changed.isEmpty || mustReconcile || finished else { return }
        var changes = FileChanges(directories: changed, needsFullReconciliation: mustReconcile)
        changes.historyDone = finished
        callback.handler(changes)
    }
}
