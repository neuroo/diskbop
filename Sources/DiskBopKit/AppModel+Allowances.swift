//
//  AppModel+Allowances.swift
//  DiskBop
//
//  Allowances and the "Right now" strip. Both are read from work a refresh
//  had already done, so neither costs a disk read of its own.
//

import Foundation
import DiskBopCore

@MainActor
extension AppModel {

    // MARK: - Allowances

    /// Gives a folder an allowance, or takes it away when `bytes` is nil.
    func setAllowance(_ bytes: Int64?, forPath path: String, on disk: Disk) {
        if let bytes, bytes > 0 {
            guard disk.allowances[path] != nil
                || disk.allowances.count < Allowances.maximumPerDisk else { return }
            disk.allowances[path] = bytes
        } else {
            disk.allowances.removeValue(forKey: path)
            disk.overAllowances.remove(path)
        }
        saveRecords()
    }

    /// One reading for one row, without measuring every allowance on the disk.
    func allowanceReading(forNode node: Int32, on disk: Disk) -> Allowances.Reading? {
        guard let inventory = disk.inventory else { return nil }
        let path = inventory.path(of: Int(node))
        guard let limit = disk.allowances[path] else { return nil }
        let index = Int(node)
        let flags = inventory.flags(of: index)
        return Allowances.Reading(
            path: path,
            limit: limit,
            used: inventory.allocatedSize[index],
            isPartial: flags.contains(.incompleteSubtree),
            node: node
        )
    }

    /// Re-measures after a refresh and says so once when a folder crosses.
    ///
    /// The 5% hysteresis lives in the core; what is here is the once-a-day
    /// rule, which is the difference between being told something and being
    /// nagged.
    func checkAllowances(for disk: Disk, now: Date = Date()) {
        guard !disk.allowances.isEmpty else { return }
        let readings = disk.allowanceReadings
        let crossings = Allowances.crossings(readings, wereOver: disk.overAllowances)
        disk.overAllowances = crossings.over
        guard let first = crossings.newlyOver.first else { return }
        guard settings.notifiesWhenFillingFast else { return }
        if let last = disk.lastAllowanceNotice,
           now.timeIntervalSince(last) < Notices.quietPeriod { return }
        disk.lastAllowanceNotice = now
        Notices.overAllowance(
            disk: disk.volume.name,
            identity: disk.identity,
            reading: first
        )
    }

    // MARK: - Right now

    /// Files what a refresh saw into the ten-minute ring.
    func noteActivity(_ deltas: [String: Int64], for disk: Disk, at moment: Date = Date()) {
        guard !deltas.isEmpty else { return }
        disk.activity.append(deltas, at: moment)
    }

    /// What to say above the timeline, or nothing at all.
    ///
    /// A disk nobody is reading says nothing: the ring would be stale, and
    /// "Right now" about a disk that is not being watched is a claim DiskBop
    /// cannot make.
    func rightNow(for disk: Disk, now: Date = Date()) -> String? {
        guard case .watching = disk.state, let inventory = disk.inventory else { return nil }
        let scope = inventory.path(of: Int(query.scope))
        return ActivityRing.sentence(disk.activity.entries(under: scope, now: now), now: now)
    }

    /// This Mac's name. It goes on a map and on a list so the person receiving
    /// one knows who it came from, and it is the only thing about this Mac
    /// that ever travels.
    ///
    /// From `ProcessInfo`, not from `Host.current()`: `NSHost` lives in
    /// CFNetwork, and one call to it put a networking framework in the link
    /// list of an app whose first promise is that it has none. The CI check
    /// caught it, which is what that check is for.
    var thisMacName: String {
        let name = ProcessInfo.processInfo.hostName
        // "bean.local" is how the machine names itself; the ".local" is Bonjour
        // furniture and means nothing to the person reading it.
        let trimmed = name.hasSuffix(".local") ? String(name.dropLast(6)) : name
        return trimmed.isEmpty ? "this Mac" : trimmed
    }

    // MARK: - Faces

    /// Which face the mascot wears. It changes on an event — a scan starting,
    /// a forecast turning — and never on a timer.
    var mascotFace: Mascot.Face {
        if disks.contains(where: { $0.phase != nil }) { return .alert }
        if disks.contains(where: { $0.weather.band == .fillingFast }) { return .concerned }
        return .resting
    }
}
