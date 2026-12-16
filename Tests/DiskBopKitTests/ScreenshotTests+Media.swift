//
//  ScreenshotTests+Media.swift
//  DiskBopKitTests
//
//  The Reel, and the last screen before anything moves. Both are rendered from
//  the same sample data as the rest — the review sheet especially, because it
//  is the one screen whose job is to say what each thing actually is before
//  somebody decides about it.
//

import CoreGraphics
import Testing
@testable import DiskBopCore
@testable import DiskBopKit

extension ScreenshotTests {

    @Test("the reel", .enabled(if: isEnabled))
    func mediaScreen() async throws {
        let model = SampleDisks.model()
        model.tab = .media
        try await renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1120, height: 760),
            named: "19-media"
        )
    }

    @Test("the reel, with a lens on", .enabled(if: isEnabled))
    func mediaBursts() async throws {
        let model = SampleDisks.model()
        model.tab = .media
        model.mediaQuery.lens = .bursts
        // Opened, which is what a burst looks like once somebody asks to see
        // what is in it.
        let disk = try #require(model.selectedDisk)
        _ = try #require(disk.inventory)
        let set = ModelFixtures.mediaSet(on: disk, in: model)
        model.expandedStacks = Set(MediaGrouping.bursts(in: set).map(\.leader))
        try await renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1120, height: 760),
            named: "20-media-bursts"
        )
    }

    @Test("a long media filter in the narrowest window", .enabled(if: isEnabled))
    func mediaFilter() async throws {
        let model = SampleDisks.model()
        model.tab = .media
        model.mediaQuery.lens = .alsoElsewhere
        try await renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 900, height: 680),
            named: "46-media-filter"
        )
    }

    @Test("the reel on a disk Spotlight hasn't indexed", .enabled(if: isEnabled))
    func mediaWithoutSpotlight() async throws {
        let model = SampleDisks.model()
        model.tab = .media
        model.selectedDisk?.mediaTable = MediaTable()
        try await renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1120, height: 760),
            named: "21-media-no-spotlight"
        )
    }

    @Test("sifting", .enabled(if: isEnabled))
    func siftScreen() async throws {
        let model = SampleDisks.model()
        model.tab = .media
        let disk = try #require(model.selectedDisk)
        let inventory = try #require(disk.inventory)
        let media = ModelFixtures.mediaSet(on: disk, in: model)
        model.sift(media.items.map(\.node), on: disk)
        try await renderBoth(
            SiftView(model: model, disk: disk, revision: inventory.revision),
            size: CGSize(width: 900, height: 620),
            named: "22-sift"
        )
    }

    @Test("moving an event to a disk", .enabled(if: isEnabled))
    func offloadSheet() async throws {
        let model = SampleDisks.model()
        let disk = try #require(model.selectedDisk)
        _ = try #require(disk.inventory)
        let media = ModelFixtures.mediaSet(on: disk, in: model)
        model.choose(media.items.prefix(4).map(\.node), on: disk)
        try await renderBoth(
            OffloadSheet(model: model, disk: disk),
            size: CGSize(width: 640, height: 560),
            named: "23-offload-sheet"
        )
    }

    @Test("what the move did", .enabled(if: isEnabled))
    func offloadOutcome() async throws {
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
        try await renderBoth(
            OffloadSheet(model: model, disk: disk),
            size: CGSize(width: 640, height: 560),
            named: "24-offload-outcome"
        )
    }

    @Test("where the media came from", .enabled(if: isEnabled))
    func mediaSources() async throws {
        let model = SampleDisks.model()
        model.tab = .media
        model.mediaQuery.lens = .all
        model.isShowingSources = true
        try await renderBoth(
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
    func reviewSheet() async throws {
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

        try await renderBoth(
            ReviewSheet(model: model, disk: disk),
            size: CGSize(width: 620, height: 560),
            named: "27-review"
        )
    }
}
