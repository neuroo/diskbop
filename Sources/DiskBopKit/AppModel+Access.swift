//
//  AppModel+Access.swift
//  DiskBop
//

import Foundation
import DiskBopCore

@MainActor
extension AppModel {
    func restoreAccess(for disk: Disk) {
        guard !disk.isEjecting, !disk.isMap, disk.accessURL == nil, disk.volume.isMounted,
              let bookmark = disk.bookmark else { return }
        guard let resolved = FolderAccess.resolve(bookmark) else {
            disk.failure = "Choose your folder again to resume file updates."
            return
        }
        let grant = FolderAccess.Grant(url: resolved.url)
        guard FolderAccess.belongs(resolved.url, to: disk.volume) else {
            grant?.release()
            disk.failure = "The saved folder is unavailable on this disk. Choose it again."
            return
        }
        if let refreshed = resolved.refreshed { disk.bookmark = refreshed }
        disk.grant = grant
        disk.accessURL = resolved.url
        disk.failure = nil
        if let index = disk.inventory, !disk.includes(index) {
            clearFileData(for: disk)
            disk.toolFolders = [:]
        }
    }

    /// Only an explicit click on a disk asks to expand access. Restoring a saved
    /// view or watching capacity should never put a dialog in front of someone.
    func exploreDisk(_ disk: Disk) {
        guard disks.contains(where: { $0 === disk }), !disk.isEjecting else { return }
        open(disk: disk)
        if tab == .tools { tab = .space }
        guard !disk.isMap, disk.volume.isMounted else { return }
        if !disk.hasDiskAccess {
            requestAccess(for: disk, wholeDisk: true)
        } else if disk.inventory == nil, !disk.state.isBusy {
            Task { await scan(disk) }
        } else if query.scope != 0 || query.isFiltering {
            query = FileQuery()
            query.sort = settings.defaultSort
            runQuery()
        }
    }

    /// Reuse the same picker as Scan Details when a skipped folder is
    /// opened directly in the browser. Declining keeps the current scope.
    func chooseSkippedFolder(_ node: Int32, on disk: Disk, in inventory: Inventory) {
        let flags = inventory.flags(of: Int(node))
        guard flags.contains(.directory), flags.isDisjoint(with: [.removed, .package, .insidePackage]),
              disk.includes(inventory), !disk.state.isBusy else { return }
        requestAccess(for: disk, wholeDisk: false, startingAt: inventory.url(of: Int(node)))
    }

    /// The picker grants access only to the selection, even if it opens at "/".
    /// Keep the previous index and grant active until a replacement is approved.
    func requestAccess(for disk: Disk, wholeDisk: Bool, startingAt: URL? = nil) {
        guard !disk.isEjecting, !disk.isMap, let mount = disk.volume.url,
              disks.contains(where: { $0 === disk }), !isTrashing, offloadRun == nil else { return }
        let suggestion = startingAt ?? (wholeDisk || !disk.volume.isRoot ? mount : URL(filePath: userHome))
        var message = wholeDisk
            ? "Select “\(disk.volume.name)” to explore this disk, or choose a folder to limit the scan. "
                + "DiskBop reads names, dates and sizes. macOS may restrict some folders."
            : "Choose a folder on \(disk.volume.name). DiskBop will scan file names, sizes and dates, "
                + "including hidden items."
        if startingAt != nil {
            message = "Choose this folder to scan it separately. This will replace the current disk view. "
                + "Some folders are reserved by macOS."
        }
        let previous = disk.scopeID
        let prompt = wholeDisk ? "Allow & Scan" : "Scan Folder"
        guard let url = accessPicker(suggestion, message, prompt),
              disk.scopeID == previous, disk.volume.url == mount, !isTrashing, offloadRun == nil,
              authorize(url, for: disk) else { return }
        let scope = disk.scopeID
        Task {
            guard disk.scopeID == scope else { return }
            await scan(disk)
        }
    }

    @discardableResult
    func authorize(_ url: URL, for disk: Disk) -> Bool {
        guard !disk.isEjecting, !disk.isMap, disk.volume.isMounted,
              disks.contains(where: { $0 === disk }) else { return false }
        let grant = FolderAccess.Grant(url: url)
        guard FolderAccess.belongs(url, to: disk.volume) else {
            grant?.release()
            disk.failure = "Choose a folder on \(disk.volume.name), or select its disk first."
            return false
        }
        guard FolderAccess.isReadable(url) else {
            grant?.release()
            disk.failure = "DiskBop couldn’t open this folder. Choose a readable folder."
            return false
        }

        let oldRoot = disk.accessURL ?? disk.inventory?.root
        let changed = oldRoot?.standardizedFileURL.path != url.standardizedFileURL.path
        stopFileUpdates(for: disk)
        cancelMedia(for: disk)
        stopFindingDuplicates(on: disk)
        disk.scopeID = UUID()
        disk.capacityInFlight = false
        disk.grant?.release()
        if changed {
            diskWork.stopEverything(on: disk.identity)
            clearFileData(for: disk)
            disk.toolFolders = [:]
            disk.allowances = [:]
            disk.overAllowances = []
            disk.lastAllowanceNotice = nil
            if oldRoot != nil { StoredState.discardIndex(for: disk.identity) }
        }
        disk.grant = grant
        disk.accessURL = url
        disk.bookmark = disk.volume.isTemporaryImage ? nil : FolderAccess.bookmark(for: url)
        disk.failure = nil
        startWatching(disk)
        saveRecords()
        return true
    }

    func clearFileData(for disk: Disk) {
        cancelHistoryWork(on: disk)
        disk.inventory = nil
        disk.hasLoadedHistory = false
        disk.hasLoadedChanges = false
        if disk.volume.isEncrypted { disk.toolFolders = [:] }
        disk.childIndex = nil
        disk.lastSavedRevision = nil
        disk.agentIndexDate = nil
        disk.filesUpdatedAt = nil
        disk.lastCheckedAt = nil
        disk.indexSavedAt = nil
        disk.loadedSnapshot = nil
        disk.loadedAt = nil
        disk.memorySnapshots = []
        disk.lastSnapshotDay = nil
        disk.gap = nil
        disk.changeLog = ChangeLog()
        disk.activity.clear()
        disk.twins = nil
        disk.duplicates = nil
        disk.duplicatesTakenAt = nil
        disk.duplicatesOutOfDate = false
        disk.duplicateProgress = nil
        disk.stoppedAtEntryLimit = false
        disk.mediaUpdatedAt = nil
        disk.isGatheringMedia = false
        disk.clearScanSummary()
        dropMediaTable(for: disk)
        if selectedDisk === disk {
            resetDiskSelection()
            query = FileQuery()
            query.sort = settings.defaultSort
            runQuery()
        }
    }
}

extension Disk {
    var hasDiskAccess: Bool {
        guard let root = volume.url, let accessURL, !isMap else { return false }
        return accessURL.standardizedFileURL.path == root.standardizedFileURL.path
    }

    func includes(_ inventory: Inventory) -> Bool {
        guard let accessURL else { return false }
        return accessURL.standardizedFileURL.path == inventory.root.standardizedFileURL.path
    }

    var allowsFileChanges: Bool {
        guard !isEjecting, !isMap, volume.isMounted, volume.isRoot || !volume.isReadOnly,
              let inventory, includes(inventory) else { return false }
        return true
    }
}
