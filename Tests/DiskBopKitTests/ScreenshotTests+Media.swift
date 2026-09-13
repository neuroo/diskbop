//
//  ScreenshotTests+Media.swift
//  DiskBopKitTests
//
//  The Reel, and the last screen before anything moves. Both are rendered from
//  the same sample data as the rest — the review sheet especially, because it
//  is the one screen whose job is to say what each thing actually is before
//  somebody decides about it.
//

import AppKit
import SwiftUI
import Testing
@testable import DiskBopCore
@testable import DiskBopKit

extension ScreenshotTests {

    @Test("the reel", .enabled(if: isEnabled))
    func mediaScreen() throws {
        let model = SampleDisks.model()
        model.tab = .media
        try renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1120, height: 760),
            named: "19-media"
        )
    }

    @Test("the reel, with a lens on", .enabled(if: isEnabled))
    func mediaBursts() throws {
        let model = SampleDisks.model()
        model.tab = .media
        model.mediaQuery.lens = .bursts
        // Opened, which is what a burst looks like once somebody asks to see
        // what is in it.
        let disk = try #require(model.selectedDisk)
        let inventory = try #require(disk.inventory)
        let set = model.mediaSet(for: disk)
        model.expandedStacks = Set(MediaGrouping.bursts(in: set).map(\.leader))
        _ = inventory
        try renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1120, height: 760),
            named: "20-media-bursts"
        )
    }

    @Test("the reel on a disk Spotlight hasn't indexed", .enabled(if: isEnabled))
    func mediaWithoutSpotlight() throws {
        let model = SampleDisks.model()
        model.tab = .media
        model.selectedDisk?.mediaTable = MediaTable()
        try renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1120, height: 760),
            named: "21-media-no-spotlight"
        )
    }

    @Test("sifting", .enabled(if: isEnabled))
    func siftScreen() throws {
        let model = SampleDisks.model()
        model.tab = .media
        let disk = try #require(model.selectedDisk)
        let inventory = try #require(disk.inventory)
        let media = model.mediaSet(for: disk)
        model.sift(media.items.map(\.node), on: disk)
        try renderBoth(
            SiftView(model: model, disk: disk, inventory: inventory)
                .frame(width: 900, height: 620),
            size: CGSize(width: 900, height: 620),
            named: "22-sift"
        )
    }

    @Test("moving an event to a disk", .enabled(if: isEnabled))
    func offloadSheet() throws {
        let model = SampleDisks.model()
        let disk = try #require(model.selectedDisk)
        let inventory = try #require(disk.inventory)
        let media = model.mediaSet(for: disk)
        model.choose(media.items.prefix(4).map(\.node), on: disk)
        try renderBoth(
            OffloadSheet(model: model, disk: disk),
            size: CGSize(width: 640, height: 560),
            named: "23-offload-sheet"
        )
        _ = inventory
    }

    @Test("what the move did", .enabled(if: isEnabled))
    func offloadOutcome() throws {
        let model = SampleDisks.model()
        let disk = try #require(model.selectedDisk)
        model.offloadOutcome = OffloadOutcome(
            moved: 39,
            bytes: 41_000_000_000,
            destination: "/Volumes/Travel backup/Archive",
            destinationName: "Travel backup",
            diskName: disk.volume.name,
            failures: [OffloadOutcome.Failure(
                name: "Holiday 2019.mov",
                reason: "only in iCloud, download it in Finder first"
            )]
        )
        try renderBoth(
            OffloadSheet(model: model, disk: disk),
            size: CGSize(width: 640, height: 560),
            named: "24-offload-outcome"
        )
    }

    @Test("where the media came from", .enabled(if: isEnabled))
    func mediaSources() throws {
        let model = SampleDisks.model()
        model.tab = .media
        model.mediaQuery.lens = .all
        model.isShowingSources = true
        try renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1120, height: 760),
            named: "25-sources"
        )
    }

    /// The last screen before anything moves, with the shapes of item that
    /// most need explaining in front of somebody: a folder that is really a
    /// thousand things, a library, a file that lives in iCloud and so frees
    /// nothing, and an ordinary file that needs no explaining at all.
    @Test("review, with what each thing actually is", .enabled(if: isEnabled))
    func reviewSheet() throws {
        let model = SampleDisks.model()
        let disk = try #require(model.selectedDisk)
        let inventory = try #require(disk.inventory)

        // None of these is inside another: a folder and something within it
        // collapse to the folder, which is right and is not what this screen
        // is here to show.
        for name in ["Lisbon 2019", "Photo Library.photoslibrary", "Holiday 2019.mov",
                     "Notes and contracts.pdf"] {
            let node = try #require(
                (1..<inventory.count).first { inventory.name(of: $0) == name },
                "the sample tree needs \(name)"
            )
            model.review.toggle(node: Int32(node), in: inventory)
        }
        #expect(model.review.count == 4)

        try renderBoth(
            ReviewSheet(model: model, disk: disk),
            size: CGSize(width: 620, height: 560),
            named: "14-review"
        )
    }
}
