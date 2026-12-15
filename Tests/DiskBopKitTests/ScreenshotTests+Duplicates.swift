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
    func duplicatesScreen() async throws {
        let model = SampleDisks.model()
        model.tab = .duplicates
        let disk = try #require(model.selectedDisk)
        let inventory = try #require(disk.inventory)

        // Files that could plausibly be the same file. This used to take
        // the three largest in the tree, which put a `.zip` and two `.mov`s in
        // one group as byte-identical — nonsense on the one screen whose whole
        // job is to be believed, and the picture the README shows.
        //
        // The sample tree has the real shapes in it: the same installer left
        // in two folders, and what Finder's Duplicate makes.
        func nodes(named name: String) -> [Int32] {
            (1..<inventory.count)
                .filter { inventory.name(of: $0) == name }
                .map(Int32.init)
        }
        // Two folders, one installer left in each.
        let installers = nodes(named: "Xcode 15 installer.dmg")
        #expect(installers.count == 2, "the sample tree needs the installer in two places")
        let copies = nodes(named: "Client archive 2023.zip")
            + nodes(named: "Client archive 2023 copy.zip")
        #expect(copies.count == 2, "the sample tree needs a Finder duplicate")

        var report = Duplicates.Report()
        report.filesRead = 4
        report.bytesRead = 8_680_000_000
        report.groups = [
            Duplicates.Group(nodes: installers, bytes: 1_240_000_000, sharingStorage: []),
            // The second name carries no storage of its own, so removing it
            // frees nothing at all.
            Duplicates.Group(
                nodes: copies,
                bytes: 3_100_000_000,
                sharingStorage: [copies[1]]
            ),
        ]
        disk.duplicates = report
        disk.duplicatesOfIndex = inventory.generation

        try await renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1120, height: 760),
            named: "26-duplicates"
        )
    }
}
