//
//  FoundationDirectoryScanner.swift
//  DiskBopCore
//

import Foundation

/// The portable engine: `FileManager`'s enumerator with the same properties
/// prefetched that the bulk engine asks the kernel for.
///
/// It exists for two reasons, and neither is a hedge. It is the **reference**
/// the fast engine is measured and checked against — `ScannerAgreementTests`
/// requires the two to produce the same tree — and it is the **fallback** for
/// a filesystem that answers `getattrlistbulk` with a different attribute set
/// than it was asked for, where parsing by fixed offsets would invent sizes.
///
/// Prefetching matters: without `includingPropertiesForKeys` every property
/// read is a separate trip to the filesystem, so leaving it out would make the
/// comparison flattering rather than fair.
public enum FoundationDirectoryScanner {

    public static let engineName = "foundation"

    /// Prefetched for every entry, and kept deliberately short. Two keys that
    /// look like they belong here are measured out of it:
    ///
    /// - `.isUbiquitousItemKey` asks the ubiquity service about every file and
    ///   costs fifteen times the whole walk. Whether a file is a cloud
    ///   placeholder is read below, from `st_flags`, only for the few entries
    ///   that could be one.
    /// - `.isPackageKey` consults Launch Services. It is also *more* than the
    ///   bulk engine knows, and the two engines have to agree, so both decide
    ///   what a package is from the extension.
    private static let keys: [URLResourceKey] = [
        .isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey,
        .fileSizeKey, .totalFileAllocatedSizeKey, .contentModificationDateKey,
    ]

    public static func scan(
        root: URL,
        options: ScanOptions = ScanOptions(),
        token: ScanToken = ScanToken(),
        progress: (@Sendable (ScanProgress) -> Void)? = nil
    ) -> Result<ScanResult, ScanFailure> {
        let started = DispatchTime.now()
        let path = root.path(percentEncoded: false)
        var rootIsFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &rootIsFolder),
              rootIsFolder.boolValue else {
            return .failure(ScanFailure(path: path, errorCode: ENOTDIR))
        }

        let storage = InventoryStorage()
        storage.appendRoot(name: root.lastPathComponent.isEmpty ? path : root.lastPathComponent)

        var enumerationOptions: FileManager.DirectoryEnumerationOptions = [.producesRelativePathURLs]
        if !options.includeHidden { enumerationOptions.insert(.skipsHiddenFiles) }

        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: keys, options: enumerationOptions
        ) else {
            return .failure(ScanFailure(path: path, errorCode: EACCES))
        }

        let rootVolume = try? root.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier
        var frontier = Frontier()
        var statistics = ScanStatistics()
        var reachedLimit = false
        var reporter = ProgressReporter(progress)

        while let url = enumerator.nextObject() as? URL {
            if token.isCancelled { break }
            if storage.count >= options.maximumEntries {
                reachedLimit = true
                break
            }
            let level = enumerator.level
            guard level >= 1 else { continue }
            frontier.descend(to: level)
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else {
                enumerator.skipDescendants()
                continue
            }
            // Only a directory can be a mount point, so only a directory pays
            // for the volume check.
            if isDirectory(values), !crossable(url, rootVolume: rootVolume, options: options) {
                enumerator.skipDescendants()
                continue
            }

            let node = append(url, values, at: frontier, options: options, to: storage)
            if isDirectory(values) {
                statistics.directories += 1
                frontier.enter(node, named: url.lastPathComponent)
            }
            reporter.report(storage, directory: url.lastPathComponent)
        }

        statistics.entries = storage.count - 1
        statistics.workerCount = 1
        statistics.engine = engineName
        statistics.duration = Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1e9

        let deviceID = (try? FileManager.default.attributesOfItem(atPath: path)[.systemNumber]) as? Int32
        return .success(ScanResult(
            inventory: Inventory.finished(
                storage, root: root, deviceID: deviceID ?? 0, stoppedEarly: reachedLimit
            ),
            statistics: statistics,
            wasCancelled: token.isCancelled,
            reachedEntryLimit: reachedLimit
        ))
    }

    /// A volume mounted inside the scanned one is a different disk with its
    /// own capacity; counting it here would attribute its contents to this
    /// disk and double them across the two.
    private static func crossable(
        _ url: URL,
        rootVolume: (NSCopying & NSSecureCoding & NSObjectProtocol)?,
        options: ScanOptions
    ) -> Bool {
        guard !options.crossMountPoints, let rootVolume,
              let volume = try? url.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier
        else { return true }
        return volume.isEqual(rootVolume)
    }

    /// Where the walk is: the node each level belongs to, and whether that
    /// level is inside a package.
    ///
    /// The bulk engine carries both down its frontier. This engine carried
    /// only the first, so everything it produced said "not inside a package"
    /// and the agreement test compared a field that was constant on one side.
    private struct Frontier {
        private var nodes: [Int32] = [0]
        private var insidePackage: [Bool] = [false]

        var parent: Int32 { nodes[nodes.count - 1] }
        var isInsidePackage: Bool { insidePackage[insidePackage.count - 1] }

        mutating func descend(to level: Int) {
            while nodes.count > level {
                nodes.removeLast()
                insidePackage.removeLast()
            }
        }

        mutating func enter(_ node: Int32, named name: String) {
            let wasInside = isInsidePackage
            nodes.append(node)
            insidePackage.append(wasInside || FileKindTable.isPackage(directoryName: name))
        }
    }

    private static func append(
        _ url: URL,
        _ values: URLResourceValues,
        at frontier: Frontier,
        options: ScanOptions,
        to storage: InventoryStorage
    ) -> Int32 {
        var flags = Inventory.Flags()
        var kind = FileKind.other
        let name = url.lastPathComponent
        if values.isDirectory == true {
            flags.insert(.directory)
            if FileKindTable.isPackage(directoryName: name) { flags.insert(.package) }
        } else if values.isSymbolicLink == true {
            // Counted as a name, never as bytes: see the bulk engine.
            flags.insert(.symbolicLink)
        } else {
            kind = FileKindTable.kind(forName: name)
        }
        if values.isHidden == true { flags.insert(.hidden) }

        let isLink = values.isSymbolicLink == true
        let allocated = isLink ? 0 : Int64(values.totalFileAllocatedSize ?? 0)
        let logical = isLink ? 0 : Int64(values.fileSize ?? 0)
        // A file with bytes but no storage is either in iCloud or entirely
        // sparse, and only `st_flags` tells them apart. That is one extra
        // `lstat` for the handful of entries that could be either, against
        // asking the ubiquity service about every entry in the tree — which
        // measured at fifteen times the cost of the whole walk.
        if allocated == 0, logical > 0, isDataless(url) { flags.insert(.dataless) }

        // The inode and how many names point at it, when the caller asked.
        // Off by default, and that is not laziness: the published comparison
        // against this engine has to be fair, and `lstat` per entry on a walk
        // that is already twenty times slower would flatter the fast one.
        // `ScannerTests.enginesAgree` turns it on, because hard-link
        // accounting is an invariant with nothing else to check it against.
        var fileID: UInt64 = 0
        if options.wantsIdentity {
            var info = stat()
            if lstat(url.path(percentEncoded: false), &info) == 0 {
                fileID = UInt64(info.st_ino)
                if !isDirectory(values), info.st_nlink > 1 { flags.insert(.hardLinked) }
            }
        }

        var batch = DirectoryBatch(
            node: frontier.parent,
            insidePackage: frontier.isInsidePackage,
            handle: nil,
            nameBytes: ContiguousArray(name.utf8),
            entries: [],
            errorCode: 0
        )
        batch.entries.append(ScannedEntry(
            nameOffset: 0,
            nameLength: UInt16(min(name.utf8.count, Int(UInt16.max))),
            flags: flags.rawValue,
            kind: kind.rawValue,
            fileID: fileID,
            logicalSize: logical,
            allocatedSize: allocated,
            modified: modifiedSeconds(values.contentModificationDate)
        ))
        _ = storage.append(batch)
        return Int32(storage.count - 1)
    }

    private static func isDirectory(_ values: URLResourceValues) -> Bool {
        values.isDirectory == true
    }

    private static func isDataless(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path(percentEncoded: false), &info) == 0 else { return false }
        return info.st_flags & UInt32(SF_DATALESS) != 0
    }

    private static func modifiedSeconds(_ date: Date?) -> Int32 {
        guard let date else { return Inventory.unknownDate }
        let seconds = Int32(clamping: Int64(date.timeIntervalSinceReferenceDate.rounded(.down)))
        return seconds == Inventory.unknownDate ? Inventory.unknownDate + 1 : seconds
    }
}
