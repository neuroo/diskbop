//
//  ScreenshotTests+Map.swift
//  DiskBopKitTests
//

import CoreGraphics
import Foundation
import Testing
@testable import DiskBopCore
@testable import DiskBopKit

extension ScreenshotTests {

    @Test("clear actions on a selected map file", .enabled(if: isEnabled))
    func selectedMapScreen() async throws {
        let model = SampleDisks.model()
        let disk = try #require(model.selectedDisk)
        let inventory = try #require(disk.inventory)
        let node = try #require((1..<inventory.count).first {
            inventory.name(of: $0) == "Conference recording.mov"
        })
        model.tab = .map
        try await renderBoth(
            MapView(model: model, disk: disk, revision: inventory.revision, selection: Int32(node)),
            size: CGSize(width: 940, height: 628),
            named: "40-map-selection"
        )
        try await renderBoth(
            MainWindow(model: model), size: CGSize(width: 900, height: 640), named: "41-compact-map"
        )
        let system = try #require(model.disks.first(where: { $0.volume.isRoot }))
        model.select(.disk(system.identity))
        let home = URL(filePath: "/Users/Robin")
        system.accessURL = home
        system.inventory = SampleDisks.inventory(named: system.volume.name, root: home)
        model.runQuery()
        try await renderBoth(
            MainWindow(model: model), size: CGSize(width: 980, height: 690), named: "42-explore-disk"
        )
        model.select(.disks)
        try await renderBoth(
            MainWindow(model: model), size: CGSize(width: 900, height: 640), named: "43-compact-overview"
        )
    }

    @Test("partial disk and folder access details", .enabled(if: isEnabled))
    func partialDiskScreen() async throws {
        let model = SampleDisks.model()
        let disk = try #require(model.disks.first(where: { $0.volume.isRoot }))
        model.select(.disk(disk.identity))
        let root = try #require(disk.volume.url)
        disk.accessURL = root
        let items: [SampleDisks.Item] = [
            .folder("Users", [.folder("Robin", SampleDisks.tree), .folder("Guest", [])]),
            .folder("Applications", [.file("Design Studio.app", 7_000_000_000, daysAgo: 31)]),
            .folder("Library", [.folder("Developer", [.file("Device Support", 3_800_000_000, daysAgo: 55)])]),
            .folder("System", [.folder("Library", [.file("Fonts", 2_400_000_000, daysAgo: 74)])]),
            .folder("private", [.folder("var", [.folder("db", [])])]),
        ]
        var index = SampleDisks.inventory(named: disk.volume.name, items: items, root: root)
        for node in 1..<index.count where ["Guest", "db"].contains(index.name(of: node)) {
            index.markUnreadable(node, errorCode: EPERM)
        }
        disk.inventory = index
        disk.childIndex = ChildIndex(index)
        model.runQuery()
        try await renderBoth(
            MainWindow(model: model), size: CGSize(width: 940, height: 660), named: "44-partial-scan"
        )
        try await renderBoth(
            ScanDetails(model: model, disk: disk),
            size: CGSize(width: 560, height: 316),
            named: "45-scan-details"
        )
    }

    @Test("the whole disk as one picture", .enabled(if: isEnabled))
    func mapScreen() async throws {
        let model = SampleDisks.model()
        model.tab = .map
        try await renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1280, height: 820),
            named: "28-map"
        )
    }
}
