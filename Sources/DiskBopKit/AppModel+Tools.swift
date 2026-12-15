//
//  AppModel+Tools.swift
//  DiskBopKit
//

import Foundation
import DiskBopCore

/// The menu and the overview can share one result. Never look for tools by
/// opening folders in the background. Only an existing index may be used.
struct ToolEstimate: Equatable, Sendable {
    let bytes: Int64
    let partial: Bool
    var candidates: Int64?
    var checked: Date?
}

extension Disk {
    func invalidateTools() {
        toolTask?.cancel()
        toolTask = nil
        tools = nil
        toolEstimate = nil
    }
}

extension AppModel {
    /// Coalesce bursts. Analyze the startup disk or a location the user
    /// explored, once the new index has been stable for a little while.
    /// No additional work for a disk watched for capacity alone.
    func prepareTools(for disk: Disk, delay: Duration = .seconds(2)) {
        guard !underMemoryPressure, disk.toolTask == nil, !disk.isMap, disk.volume.isMounted,
              disk.volume.isRoot || disk.hasViewedTools || !disk.toolFolders.isEmpty,
              let index = disk.inventory, disk.includes(index), disk.tools == nil,
              let map = disk.childIndex, map.accounts(for: index) else { return }
        let home = userHome
        let folders = disk.toolFolders
        let revision = index.revision
        let scope = disk.scopeID
        disk.toolTask = Task(priority: .utility) { [weak self, weak disk] in
            defer { if !Task.isCancelled { disk?.toolTask = nil } }
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let disk, let self, !self.underMemoryPressure,
                  let index = disk.inventory, index.revision == revision,
                  let map = disk.childIndex, map.accounts(for: index),
                  disk.toolFolders == folders, disk.scopeID == scope, self.userHome == home,
                  disk.tools == nil else { return }
            let report = await Self.recognize(in: index, children: map, home: home, folders: folders)
            guard !Task.isCancelled, disk.inventory?.revision == revision,
                  disk.scopeID == scope, self.userHome == home, disk.toolFolders == folders else { return }
            self.retainTools(report, on: disk)
        }
    }

    /// The window preempts any delay or lower priority job. The only paths
    /// entering a report are paths inside this version of this disk's index.
    func loadTools(
        on disk: Disk, inventory: Inventory, children: ChildIndex
    ) async -> ToolStorage.Report? {
        guard !Task.isCancelled, !disk.isMap, children.accounts(for: inventory),
              disk.inventory?.revision == inventory.revision else { return nil }
        disk.hasViewedTools = true
        if let cached = disk.tools, cached.home == userHome { return cached.report }
        disk.invalidateTools()
        let scope = disk.scopeID
        let folders = disk.toolFolders
        let home = userHome
        let found = await Self.recognize(in: inventory, children: children, home: home, folders: folders)
        guard !Task.isCancelled, disk.inventory?.revision == inventory.revision, userHome == home,
              disk.toolFolders == folders, disk.scopeID == scope else { return nil }
        retainTools(found, on: disk)
        return found
    }

    private func retainTools(_ report: ToolStorage.Report, on disk: Disk) {
        disk.tools = (userHome, report)
        disk.toolEstimate = ToolEstimate(bytes: report.bytes, partial: report.partial)
    }

    nonisolated private static func recognize(
        in index: Inventory, children: ChildIndex, home: String, folders: [String: String]
    ) async -> ToolStorage.Report {
        ToolStorage.report(in: index, children: children, home: home, customFolders: folders)
    }

    /// Large collections of cache files take more work than discovery.
    /// Compute their estimate only in the open window. Keep it briefly so
    /// returning to this tab does not repeat the scan of eligible subtrees.
    func toolCandidates(
        on disk: Disk,
        inventory: Inventory,
        children: ChildIndex,
        report: ToolStorage.Report,
        now: Date = Date()
    ) async -> Int64? {
        guard !Task.isCancelled, disk.allowsFileChanges, children.accounts(for: inventory),
              disk.inventory?.revision == inventory.revision, disk.tools?.home == userHome,
              let before = Calendar.current.date(byAdding: .day, value: -30, to: now) else { return nil }
        if let checked = disk.toolEstimate?.checked, let bytes = disk.toolEstimate?.candidates,
           (0..<300).contains(now.timeIntervalSince(checked)) { return bytes }
        let scope = disk.scopeID
        let folders = disk.toolFolders
        let bytes = await Self.reviewSize(report, in: inventory, children: children, before: before)
        guard !Task.isCancelled, disk.inventory?.revision == inventory.revision, disk.allowsFileChanges,
              disk.scopeID == scope, disk.tools?.home == userHome,
              disk.toolFolders == folders else { return nil }
        disk.toolEstimate?.candidates = bytes
        disk.toolEstimate?.checked = now
        return bytes
    }

    nonisolated private static func reviewSize(
        _ report: ToolStorage.Report, in inventory: Inventory, children: ChildIndex, before date: Date
    ) async -> Int64 {
        ToolStorage.review(across: report, in: inventory, children: children, before: date, limit: 0).bytes
    }
}
