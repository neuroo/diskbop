//
//  ScreenshotTests.swift
//  DiskBopKitTests
//
//  Renders the app's real screens to PNGs from sample data, so the layout can
//  be looked at without a Mac in front of it and the README's pictures cannot
//  drift from the views that made them.
//
//      DISKBOP_SCREENSHOTS=img/screenshots swift test --filter Screenshots
//
//  Every screen is also rendered in both appearances, which is the cheapest
//  way to catch a colour that was only ever defined for one of them.
//

import AppKit
import SwiftUI
import Testing
@testable import DiskBopCore
@testable import DiskBopKit

@MainActor
@Suite("Screenshots", .serialized)
struct ScreenshotTests {

    nonisolated static let directory = ProcessInfo.processInfo.environment["DISKBOP_SCREENSHOTS"]
    nonisolated static let isEnabled = directory != nil

    /// Hosted in a real window rather than handed to `ImageRenderer`.
    ///
    /// `ImageRenderer` draws the view without AppKit's layout pass, and every
    /// scrolling or lazy container in the app then comes out empty — the first
    /// attempt at this produced a picture of the background. A window does the
    /// same layout the app does, so what lands in the PNG is what someone
    /// would see.
    private func render(
        _ view: some View,
        size: CGSize,
        appearance: NSAppearance.Name,
        named name: String
    ) throws {
        let hosting = NSHostingView(
            rootView: view
                .frame(width: size.width, height: size.height)
                .environment(\.colorScheme, appearance == .darkAqua ? .dark : .light)
        )
        hosting.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: hosting.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: appearance)
        window.contentView = hosting
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        // SwiftUI settles its own layout on the run loop, so lazy rows exist
        // only after it has had a turn.
        RunLoop.current.run(until: Date().addingTimeInterval(0.35))
        hosting.layoutSubtreeIfNeeded()

        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            Issue.record("could not render \(name)")
            return
        }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            Issue.record("could not encode \(name)")
            return
        }
        let folder = URL(filePath: Self.directory ?? NSTemporaryDirectory())
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "\(name).png")
        try png.write(to: file)
        print("  \(file.path) — \(bitmap.pixelsWide)×\(bitmap.pixelsHigh)")
    }

    /// Both appearances, because a screen that reads well in one and badly in
    /// the other is not finished.
    func renderBoth(_ view: some View, size: CGSize, named name: String) throws {
        try render(view, size: size, appearance: .aqua, named: "\(name)-light")
        try render(view, size: size, appearance: .darkAqua, named: "\(name)-dark")
    }

    @Test("your disks", .enabled(if: isEnabled))
    func disksScreen() throws {
        // The full sample, so the screen shows what it actually has to say:
        // a card with a forecast, a card with a folder over its allowance, and
        // a disk carrying the note its owner wrote in the Drawer.
        let model = SampleDisks.model()
        model.select(.disks)
        try renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1120, height: 720),
            named: "01-your-disks"
        )
    }

    @Test("a disk's files", .enabled(if: isEnabled))
    func filesScreen() throws {
        let model = SampleDisks.model()
        try renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1120, height: 720),
            named: "02-files"
        )
    }

    @Test("inside a folder", .enabled(if: isEnabled))
    func browsingScreen() throws {
        let model = SampleDisks.model()
        let inventory = try #require(model.selectedDisk?.inventory)
        let footage = try #require(
            (1..<inventory.count).first { inventory.name(of: $0) == "Footage" }
        )
        model.open(folder: Int32(footage))
        try renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1120, height: 720),
            named: "09-browsing"
        )
    }

    @Test("files, filtered by age and size", .enabled(if: isEnabled))
    func filteredScreen() throws {
        let model = SampleDisks.model()
        model.query.age = .olderThan(months: 12)
        model.query.minimumBytes = 1_000_000_000
        model.runQuery()
        if let disk = model.selectedDisk, let inventory = disk.inventory {
            for node in model.results.nodes.prefix(2) {
                model.review.toggle(node: node, in: inventory)
            }
        }
        try renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1120, height: 720),
            named: "03-filtered"
        )
    }

    /// The states the product specification asks for complete designs of.
    /// Rendering them is how they stay designed rather than drifting into
    /// whatever SwiftUI does with an empty list.
    @Test("a disconnected disk keeps its results, labelled", .enabled(if: isEnabled))
    func disconnectedScreen() throws {
        let model = SampleDisks.model()
        if let disk = model.selectedDisk {
            disk.volume = SampleDisks.volume(
                name: disk.volume.name,
                connection: .external,
                media: .solidState,
                mounted: false
            )
        }
        try renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1120, height: 720),
            named: "06-disconnected"
        )
    }

    @Test("a disk nobody has allowed yet", .enabled(if: isEnabled))
    func needsAccessScreen() throws {
        let model = AppModel(settings: .temporary())
        let disks = SampleDisks.overview()
        disks[1].accessURL = nil
        model.adopt(disks)
        model.select(.disk(disks[1].identity))
        try renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1120, height: 720),
            named: "07-needs-access"
        )
    }

    @Test("the menu bar popover", .enabled(if: isEnabled))
    func menuScreen() throws {
        let model = AppModel(settings: .temporary())
        model.adopt(SampleDisks.overview())
        try renderBoth(
            MenuContent(model: model)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(Palette.surface),
            size: CGSize(width: 300, height: 370),
            named: "04-menu"
        )
    }

    /// The four drive pictures on their own, large, beside the artwork they
    /// are derived from. Iterating on them inside a full window is guesswork;
    /// at this size a wrong gradient is obvious.
    @Test("the drive artwork", .enabled(if: isEnabled))
    func driveArtwork() throws {
        let shapes: [(String, DriveArtwork.Shape)] = [
            ("Internal", .internalDrive),
            ("External", .external),
            ("Locked", .locked),
        ]
        let sheet = VStack(spacing: 28) {
            HStack(alignment: .bottom, spacing: 30) {
                Mascot(size: 200)
                ForEach(shapes, id: \.0) { name, shape in
                    VStack(spacing: 10) {
                        DriveArtwork(shape: shape, width: 190)
                        Text(name).font(.system(size: 12)).foregroundStyle(Palette.inkSoft)
                    }
                }
            }
            // The sizes they are actually used at, which is where detail that
            // looked fine at 190 turns to mud.
            HStack(alignment: .bottom, spacing: 22) {
                ForEach(shapes, id: \.0) { _, shape in
                    DriveArtwork(shape: shape, width: 116)
                }
                ForEach(shapes, id: \.0) { _, shape in
                    DriveArtwork(shape: shape, width: 64)
                }
                Mascot(size: 64)
                Mascot(size: 46)
            }
        }
        .padding(36)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { WindowBackground() }

        try renderBoth(sheet, size: CGSize(width: 1180, height: 460), named: "08-artwork")
    }

    @Test("what changed", .enabled(if: isEnabled))
    func changesScreen() throws {
        let model = SampleDisks.model()
        model.tab = .changes
        try renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1120, height: 720),
            named: "11-changes"
        )
    }

    @Test("when things were last changed", .enabled(if: isEnabled))
    func strataScreen() throws {
        let model = SampleDisks.model()
        model.tab = .strata
        try renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1120, height: 720),
            named: "12-strata"
        )
    }

    @Test("the drawer", .enabled(if: isEnabled))
    func drawerScreen() throws {
        let model = SampleDisks.model()
        model.select(.drawer)
        try renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1120, height: 720),
            named: "13-drawer"
        )
    }

    @Test("a disk label", .enabled(if: isEnabled))
    func labelCard() throws {
        let model = SampleDisks.model()
        let disk = try #require(model.drawerDisks.first)
        let card = DiskLabel.card(for: disk, folders: [
            ("Footage", 820_000_000_000),
            ("Archives", 310_000_000_000),
            ("Renders", 90_000_000_000),
        ])
        try renderBoth(
            card.padding(24).background(Palette.windowBottom),
            size: CGSize(width: 300, height: 192),
            named: "14-label"
        )
    }

    @Test("looking through somebody's disk map", .enabled(if: isEnabled))
    func mapFiles() throws {
        let model = SampleDisks.model()
        model.adopt(SampleDisks.map())
        try renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1120, height: 720),
            named: "15-map-files"
        )
    }

    @Test("a map on the disks screen, under its own heading", .enabled(if: isEnabled))
    func mapList() throws {
        let model = SampleDisks.model()
        model.adopt(SampleDisks.map())
        model.select(.disks)
        try renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1120, height: 1180),
            named: "16-map-list"
        )
    }

    @Test("the menu bar popover with a forecast", .enabled(if: isEnabled))
    func menuWeather() throws {
        let model = SampleDisks.model()
        try renderBoth(
            MenuContent(model: model)
                .frame(width: 360)
                .background { WindowBackground() },
            size: CGSize(width: 360, height: 520),
            named: "17-menu-weather"
        )
    }

    @Test("the year in files", .enabled(if: isEnabled))
    func yearSheet() throws {
        let model = SampleDisks.model()
        let disk = try #require(model.selectedDisk)
        try renderBoth(
            YearSheet(model: model, disk: disk),
            size: CGSize(width: 620, height: 720),
            named: "18-year"
        )
    }

    @Test("settings", .enabled(if: isEnabled))
    func settingsScreen() throws {
        let model = SampleDisks.model()
        try renderBoth(
            SettingsView(model: model),
            size: CGSize(width: 460, height: 500),
            named: "10-settings"
        )
    }

    @Test("about", .enabled(if: isEnabled))
    func aboutScreen() throws {
        try renderBoth(AboutView(), size: CGSize(width: 400, height: 560), named: "05-about")
    }
}

// MARK: - The Reel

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
