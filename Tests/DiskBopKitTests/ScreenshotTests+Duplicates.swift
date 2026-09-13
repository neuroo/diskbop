//
//  ScreenshotTests+Duplicates.swift
//  DiskBopKitTests
//
//  The screen that reads files, rendered from a report shaped the way a real
//  pass leaves one: a set worth removing, and a set that frees nothing.
//

import CoreGraphics
import Testing
@testable import DiskBopCore
@testable import DiskBopKit

extension ScreenshotTests {

    @Test("the same file twice", .enabled(if: isEnabled))
    func duplicatesScreen() throws {
        let model = SampleDisks.model()
        model.tab = .duplicates
        let disk = try #require(model.selectedDisk)
        let inventory = try #require(disk.inventory)

        // A report as a real pass would leave it: one set of three copies
        // worth removing, and one that is a clone and worth nothing. Files,
        // because that is what this screen compares.
        let children = ChildIndex(inventory)
        var files: [Int32] = []
        var stack: [Int32] = [0]
        while let node = stack.popLast() {
            for child in children.children(of: node) {
                if inventory.isDirectory(Int(child)) {
                    stack.append(child)
                } else {
                    files.append(child)
                }
            }
        }
        files.sort { inventory.allocatedSize[Int($0)] > inventory.allocatedSize[Int($1)] }
        let nodes = files
        var report = Duplicates.Report()
        report.filesRead = 6
        report.bytesRead = 4_200_000_000
        report.groups = [
            Duplicates.Group(
                nodes: Array(nodes.prefix(3)),
                bytes: 1_240_000_000,
                sharingStorage: []
            ),
            Duplicates.Group(
                nodes: Array(nodes.dropFirst(3).prefix(2)),
                bytes: 610_000_000,
                sharingStorage: [nodes.dropFirst(4).first ?? 0]
            ),
        ]
        disk.duplicates = report
        disk.duplicatesOfIndex = inventory.count

        try renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1120, height: 760),
            named: "26-duplicates"
        )
    }
}
