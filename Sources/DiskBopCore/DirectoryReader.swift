//
//  DirectoryReader.swift
//  DiskBopCore
//

// The analyzer reports this import as unused and it is not: `getattrlistbulk`,
// `errno` and the error constants below all come from it, and the file does not
// compile without it. Checked, not assumed.
// swiftlint:disable:next unused_import
import Darwin

/// Reads one directory's entries into packed columns, reusing a single buffer.
///
/// Shared by the full scan and by the refresh that follows a change, so
/// "re-read this one folder" is the same code path as "read the whole disk" —
/// which is what lets a refresh cost a syscall or two instead of a rescan.
struct DirectoryReader {
    let options: ScanOptions
    let rootDevice: Int32
    let token: ScanToken
    private let buffer: UnsafeMutableRawPointer
    private let capacity: Int

    init(options: ScanOptions, rootDevice: Int32, token: ScanToken) {
        self.options = options
        self.rootDevice = rootDevice
        self.token = token
        self.capacity = options.bufferBytes
        self.buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 16)
    }

    /// Not a `deinit`: this is a value type held in a worker's stack frame, and
    /// the buffer's lifetime is the worker's, not a copy's.
    func release() { buffer.deallocate() }

    func read(
        _ pending: PendingDirectory,
        into buffers: inout ScanBuffers,
        statistics: inout ScanStatistics
    ) -> DirectoryBatch {
        let handle: DirectoryHandle
        switch pending.location {
        case .opened(let opened):
            handle = opened
        case .child(let parent, let name):
            switch DirectoryHandle.open(name: name, in: parent) {
            case .success(let opened):
                handle = opened
            case .failure(let failure):
                return DirectoryBatch(
                    node: pending.node,
                    insidePackage: pending.insidePackage,
                    handle: nil,
                    nameBytes: [],
                    entries: [],
                    errorCode: failure.code
                )
            }
        }

        let failure = fill(from: handle, into: &buffers, statistics: &statistics)
        return DirectoryBatch(
            node: pending.node,
            insidePackage: pending.insidePackage,
            handle: failure == 0 ? handle : nil,
            nameBytes: buffers.names,
            entries: buffers.entries,
            errorCode: failure
        )
    }

    /// Zero when the whole directory was read. Otherwise the `errno` that
    /// stopped it, which becomes stated missing coverage rather than a
    /// silently shorter list.
    func fill(
        from handle: DirectoryHandle,
        into buffers: inout ScanBuffers,
        statistics: inout ScanStatistics
    ) -> Int32 {
        statistics.directories += 1
        var list = AttributeRequest.list()
        let limit = max(1, options.maximumEntries)
        while true {
            if token.isCancelled { return ECANCELED }
            let count = getattrlistbulk(
                handle.descriptor, &list, buffer, capacity, AttributeRequest.options
            )
            statistics.bulkCalls += 1
            if count == 0 { return 0 }
            if count < 0 {
                if errno == EINTR { continue }
                return errno
            }

            var reader = AttributeReader(buffer: buffer, byteCount: capacity, entryCount: Int(count))
            while true {
                let entry: DirectoryEntry?
                do {
                    entry = try reader.next()
                } catch {
                    // A filesystem that packs a different set of attributes
                    // than it was asked for would be parsed as nonsense. Stop
                    // and report it rather than invent sizes.
                    return ENOTSUP
                }
                guard let entry else { break }
                if !options.crossMountPoints, entry.deviceID != rootDevice, entry.deviceID != 0 {
                    continue
                }
                if options.avoidsDataMirror, entry.isDirectory, entry.name.count == 4,
                   entry.name.elementsEqual("Data".utf8), handle.isSystemVolumes { continue }
                DirectoryScanner.append(
                    entry,
                    to: &buffers.entries,
                    names: &buffers.names,
                    includeHidden: options.includeHidden
                )
            }
            // The root occupies one slot. Keep one bulk read of evidence
            // that more entries existed, even in a single enormous folder.
            if buffers.entries.count >= limit { return EOVERFLOW }
        }
    }
}

/// The columns one directory is read into, reused across directories so a scan
/// allocates a handful of times rather than once per folder.
struct ScanBuffers {
    var names = ContiguousArray<UInt8>()
    var entries = ContiguousArray<ScannedEntry>()

    mutating func reset() {
        // The assembler can still own the previous batch. A shared
        // removeAll(keepingCapacity:) allocates a fresh buffer of that
        // capacity for every subsequent directory, even an empty one.
        names.removeAll(keepingCapacity: names.capacity <= 64 * 1024)
        entries.removeAll(keepingCapacity: entries.capacity <= 1024)
    }
}
