//
//  Duplicates.swift
//  DiskBop
//

/// Files that are the same file twice.
///
/// Everything else in DiskBop compares names, sizes and dates and says so. This
/// is the one question that cannot be answered that way: two photos with
/// different names, saved on different days, byte for byte identical. Answering
/// it means reading them, which is why it happens only when somebody presses
/// the button that says so.
///
/// What makes DiskBop's answer worth more than a duplicate finder's is what
/// it already knows about the ones that are not really two copies. A hard
/// link's second name, an APFS clone made by duplicating a file in Finder, a
/// symbolic link — each of those looks like a duplicate to anything that reads
/// bytes, and deleting one frees *nothing*. They are separated out here and
/// labelled, rather than offered as space somebody can get back.
public enum Duplicates {

    /// How much of a file is read before it is worth reading all of it.
    ///
    /// Two files of exactly the same size that differ at all almost always
    /// differ in their first or last few kilobytes — a header, a footer, an
    /// index at the end of a zip. Sixty-four kilobytes from each end kills
    /// nearly every false pair for the price of two reads.
    public static let sampleBytes = 64 * 1024

    /// Read in chunks, so a stop is felt immediately and a hundred-gigabyte
    /// video never sits in memory.
    public static let chunkBytes = 4 * 1_048_576

    /// Below this a file is not worth anybody's attention: a thousand
    /// identical empty files are not what somebody means by duplicates, and
    /// removing them frees nothing worth the risk.
    public static let minimumBytes: Int64 = 4 * 1024

    /// One set of files that are byte for byte the same.
    public struct Group: Sendable, Equatable, Identifiable {
        /// The nodes, largest-path-first order preserved from the index.
        public let nodes: [Int32]
        /// What one of them takes, which is what all of them take.
        public let bytes: Int64
        /// The ones among these that share their storage with another member —
        /// a hard link's second name, or a clone. Removing one of these frees
        /// nothing while its partner is still there.
        public let sharingStorage: Set<Int32>

        public var id: Int32 { nodes.first ?? -1 }
        public var count: Int { nodes.count }

        /// What keeping one copy and removing the rest would actually free.
        ///
        /// Copies that share their storage with a copy that is staying are not
        /// counted: the bytes are one set of bytes and they are not going
        /// anywhere.
        public var recoverable: Int64 {
            let removable = nodes.dropFirst().filter { !sharingStorage.contains($0) }
            return Int64(removable.count) * bytes
        }
    }

    /// What the whole pass found.
    public struct Report: Sendable, Equatable {
        public var groups: [Group] = []
        /// Files that were read to answer this. Stated, because reading them
        /// is the thing this feature does that nothing else in DiskBop does.
        public var filesRead = 0
        public var bytesRead: Int64 = 0
        /// Files that could not be read — permissions, or a disk that went
        /// away mid-pass. Never silently treated as unique.
        public var unreadable = 0
        /// Files whose bytes live only in iCloud. Reading one would download
        /// it, so they are skipped and counted.
        public var skippedCloudOnly = 0
        public var wasStopped = false

        public init() {}

        /// Keeping one of each and removing the rest.
        public var recoverable: Int64 { groups.reduce(0) { $0 + $1.recoverable } }
        public var duplicateFiles: Int { groups.reduce(0) { $0 + $1.count - 1 } }
        public var isEmpty: Bool { groups.isEmpty }
    }

    /// One file, as the pass needs it.
    public struct Candidate: Sendable, Equatable {
        public let node: Int32
        public let path: String
        public let bytes: Int64
        /// The identity of the bytes: a hard link's inode, or a clone's origin.
        /// Two candidates with the same one are two names for one set of bytes.
        public let storageID: UInt64

        public let fileID: UInt64
        public let deviceID: Int32
        public let modified: Int32
        public let cloudOnly: Bool

        public init(
            node: Int32,
            path: String,
            bytes: Int64,
            storageID: UInt64,
            fileID: UInt64 = 0,
            deviceID: Int32 = 0,
            modified: Int32 = Inventory.unknownDate,
            cloudOnly: Bool = false
        ) {
            self.node = node
            self.path = path
            self.bytes = bytes
            self.storageID = storageID
            self.fileID = fileID
            self.deviceID = deviceID
            self.modified = modified
            self.cloudOnly = cloudOnly
        }
    }

    /// Which files are worth reading at all.
    ///
    /// Two files of different sizes cannot be the same file, and the index
    /// already knows every size — so the overwhelming majority of a disk is
    /// ruled out here, for free, without opening anything. Only sizes shared
    /// by two or more files survive.
    public static func candidates(
        in inventory: Inventory,
        under scope: Int32 = 0,
        children: ChildIndex,
        minimumBytes: Int64 = minimumBytes,
        includeHidden: Bool = true,
        token: ScanToken? = nil
    ) -> [Candidate] {
        let options = Options(minimum: minimumBytes, hidden: includeHidden, token: token)
        let sizes = countSizes(inventory, scope, children, options)
        var candidates: [Candidate] = []
        visit(inventory, scope, children, options) { child, size in
            guard (sizes[size] ?? 0) > 1 else { return }
            let at = Int(child)
            let id = inventory.fileID[at]
            candidates.append(Candidate(
                node: child,
                path: inventory.path(of: at),
                bytes: size,
                storageID: inventory.cloneIDs[id] ?? id,
                fileID: id,
                deviceID: inventory.deviceID,
                modified: inventory.modified[at],
                cloudOnly: inventory.flags(of: at).contains(.dataless)
            ))
        }
        return options.stopped ? [] : candidates
    }

    /// The estimate displayed before a scan needs no file paths. Count sizes
    /// in one pass without building candidate objects or opening any file.
    public static func estimate(
        in index: Inventory, under scope: Int32 = 0, children: ChildIndex, includeHidden: Bool = true
    ) -> (files: Int, bytes: Int64) {
        let options = Options(minimum: minimumBytes, hidden: includeHidden, token: nil)
        let sizes = countSizes(index, scope, children, options)
        var files = 0
        var bytes: Int64 = 0
        for (size, count) in sizes where count > 1 {
            files += count
            bytes += Int64(count) * min(size, Int64(sampleBytes) * 2)
        }
        return (files, bytes)
    }

    private struct Options {
        let minimum: Int64
        let hidden: Bool
        let token: ScanToken?
        var stopped: Bool { Task.isCancelled || token?.isCancelled == true }
    }

    private static func countSizes(
        _ index: Inventory, _ scope: Int32, _ children: ChildIndex, _ options: Options
    ) -> [Int64: Int] {
        var sizes: [Int64: Int] = [:]
        visit(index, scope, children, options) { _, size in sizes[size, default: 0] += 1 }
        return sizes
    }

    private static func visit(
        _ index: Inventory,
        _ scope: Int32,
        _ children: ChildIndex,
        _ options: Options,
        accept: (Int32, Int64) -> Void
    ) {
        guard children.accounts(for: index), InventoryQuery.isNavigable(scope, in: index) else { return }
        var stack: [Int32] = [scope]
        var skip: Inventory.Flags = [.removed, .package, .insidePackage, .symbolicLink]
        if !options.hidden { skip.formUnion(.hiddenTree) }
        while let node = stack.popLast() {
            if options.stopped { return }
            for child in children.children(of: node) {
                let at = Int(child)
                if at & 2047 == 0, options.stopped { return }
                let flags = index.flags(of: at)
                guard flags.isDisjoint(with: skip) else { continue }
                if flags.contains(.directory) {
                    stack.append(child)
                } else if index.logicalSize[at] >= options.minimum {
                    accept(child, index.logicalSize[at])
                }
            }
        }
    }

    /// How much of the disk would have to be read to answer this.
    ///
    /// Said before anybody presses the button, because the honest version of
    /// "find duplicates" tells you what it is about to do.
    public static func work(_ candidates: [Candidate]) -> (files: Int, bytes: Int64) {
        (candidates.count, candidates.reduce(0) { $0 + min($1.bytes, Int64(sampleBytes) * 2) })
    }
}
