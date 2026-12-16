//
//  ScreenshotTests.swift
//  DiskBopKitTests
//
//  Renders the app's real screens to PNGs from sample data, so the layout can
//  be looked at without a Mac in front of it and the README's pictures cannot
//  drift from the views that made them.
//
//      DISKBOP_SCREENSHOTS="$PWD/dist/screens" swift test --no-parallel --filter ScreenshotTests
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
    ) async throws {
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
        // The media grid appears before its cross-disk matches and counts.
        // Allow both passes to finish on a busy machine.
        let media = name.contains("-media") || name.hasPrefix("25-sources")
        try await Task.sleep(for: .milliseconds(media ? 900 : 350))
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
    func renderBoth(_ view: some View, size: CGSize, named name: String) async throws {
        try await render(view, size: size, appearance: .aqua, named: "\(name)-light")
        try await render(view, size: size, appearance: .darkAqua, named: "\(name)-dark")
    }

    @Test("where the space went", .enabled(if: isEnabled))
    func spaceScreen() async throws {
        let model = SampleDisks.model()
        let inventory = try #require(model.selectedDisk?.inventory)
        // Opened one level in, which is what a click does: the trail behind is
        // the point of the screen and a root with one column would not show it.
        let footage = try #require(
            (1..<inventory.count).first { inventory.name(of: $0) == "Footage" }
        )
        model.open(folder: Int32(footage))
        try await renderBoth(
            MainWindow(model: model),
            // The window DiskBop opens at, because this screen is the reason
            // that size was chosen.
            size: CGSize(width: 1280, height: 820),
            named: "00-space"
        )
    }

    @Test("a disk's files", .enabled(if: isEnabled))
    func filesScreen() async throws {
        let model = SampleDisks.model()
        model.tab = .files
        try await renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1120, height: 720),
            named: "02-files"
        )
    }

    @Test("inside a folder", .enabled(if: isEnabled))
    func browsingScreen() async throws {
        let model = SampleDisks.model()
        model.tab = .files
        let inventory = try #require(model.selectedDisk?.inventory)
        let footage = try #require(
            (1..<inventory.count).first { inventory.name(of: $0) == "Footage" }
        )
        model.open(folder: Int32(footage))
        try await renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1120, height: 720),
            named: "09-browsing"
        )
    }

    @Test("files, filtered by age and size", .enabled(if: isEnabled))
    func filteredScreen() async throws {
        let model = SampleDisks.model()
        model.tab = .files
        model.query.age = .olderThan(months: 12)
        model.query.minimumBytes = 1 << 30
        model.runQuery()

        // What is about to be drawn, checked before it is drawn. A
        // screenshot test asserts that a screen renders and nothing about what
        // is in it, so when `runQuery` briefly stopped filtering this suite
        // stayed green and published a picture of a list that did not match
        // its own filter chips. Every row here has to satisfy the filters the
        // chips above it show.
        let disk = try #require(model.selectedDisk)
        let inventory = try #require(disk.inventory)
        #expect(!model.results.nodes.isEmpty)
        for node in model.results.nodes {
            let name = inventory.name(of: Int(node))
            let size = inventory.allocatedSize[Int(node)]
            let isFolder = inventory.isDirectory(Int(node))
            #expect(size >= model.query.minimumBytes, "\(name) is \(ByteText.short(size))")
            #expect(!isFolder, "\(name) is a folder, and a filtered list is files")
        }
        for node in model.results.nodes.prefix(2) {
            model.review.toggle(node: node, in: inventory)
        }
        try await renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1120, height: 720),
            named: "03-filtered"
        )
    }

    /// The states the product specification asks for complete designs of.
    /// Rendering them is how they stay designed rather than drifting into
    /// whatever SwiftUI does with an empty list.
    @Test("a disconnected disk keeps its results, labelled", .enabled(if: isEnabled))
    func disconnectedScreen() async throws {
        let model = SampleDisks.model()
        if let disk = model.selectedDisk {
            disk.volume = SampleDisks.volume(
                name: disk.volume.name,
                connection: .external,
                media: .solidState,
                mounted: false
            )
        }
        try await renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1120, height: 720),
            named: "06-disconnected"
        )
    }

    @Test("a disk nobody has allowed yet", .enabled(if: isEnabled))
    func needsAccessScreen() async throws {
        let model = AppModel(settings: .temporary())
        let disks = SampleDisks.overview()
        disks[1].accessURL = nil
        model.adopt(disks)
        model.select(.disk(disks[1].identity))
        try await renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1120, height: 720),
            named: "07-needs-access"
        )
    }

    @Test("the menu bar popover", .enabled(if: isEnabled))
    func menuScreen() async throws {
        let model = AppModel(settings: .temporary())
        model.adopt(SampleDisks.overview())
        try await renderMenu(model, named: "04-menu")
    }

    func renderMenu(_ model: AppModel, named name: String) async throws {
        let menu = MenuContent(model: model).frame(width: 300).background(Palette.surface)
        let height = NSHostingView(rootView: menu).fittingSize.height.rounded(.up)
        try await renderBoth(
            menu,
            size: CGSize(width: 300, height: height),
            named: name
        )
    }

    /// The four drive pictures on their own, large, beside the artwork they
    /// are derived from. Iterating on them inside a full window is guesswork;
    /// at this size a wrong gradient is obvious.
    @Test("the drive artwork", .enabled(if: isEnabled))
    func driveArtwork() async throws {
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

        try await renderBoth(sheet, size: CGSize(width: 1180, height: 460), named: "08-artwork")
    }

    @Test("what changed", .enabled(if: isEnabled))
    func changesScreen() async throws {
        let model = SampleDisks.model()
        model.tab = .changes
        try await renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1120, height: 720),
            named: "11-changes"
        )
    }

    @Test("when things were last changed", .enabled(if: isEnabled))
    func strataScreen() async throws {
        let model = SampleDisks.model()
        model.tab = .strata
        try await renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1120, height: 720),
            named: "12-strata"
        )
    }

    @Test("the drawer", .enabled(if: isEnabled))
    func drawerScreen() async throws {
        let model = SampleDisks.model()
        model.select(.drawer)
        try await renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1120, height: 720),
            named: "13-drawer"
        )
    }

    @Test("a disk label", .enabled(if: isEnabled))
    func labelCard() async throws {
        let model = SampleDisks.model()
        let disk = try #require(model.drawerDisks.first)
        let card = DiskLabel.card(for: disk, folders: [
            ("Footage", 820_000_000_000),
            ("Archives", 310_000_000_000),
            ("Renders", 90_000_000_000),
        ])
        try await renderBoth(
            card.padding(24).background(Palette.windowBottom),
            size: CGSize(width: 300, height: 192),
            named: "14-label"
        )
    }

    @Test("looking through somebody's disk map", .enabled(if: isEnabled))
    func mapFiles() async throws {
        let model = SampleDisks.model()
        model.adopt(SampleDisks.map())
        model.tab = .files
        try await renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1120, height: 720),
            named: "15-map-files"
        )
    }

    @Test("a map on the disks screen, under its own heading", .enabled(if: isEnabled))
    func mapList() async throws {
        let model = SampleDisks.model()
        model.adopt(SampleDisks.map())
        model.select(.disks)
        try await renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1120, height: 1180),
            named: "16-map-list"
        )
    }

    @Test("the menu bar popover with a forecast", .enabled(if: isEnabled))
    func menuWeather() async throws {
        let model = SampleDisks.model()
        try await renderMenu(model, named: "17-menu-weather")
    }

    @Test("the year in files", .enabled(if: isEnabled))
    func yearSheet() async throws {
        let model = SampleDisks.model()
        let disk = try #require(model.selectedDisk)
        try await renderBoth(
            YearSheet(model: model, disk: disk),
            size: CGSize(width: 620, height: 720),
            named: "18-year"
        )
    }

    @Test("settings", .enabled(if: isEnabled))
    func settingsScreen() async throws {
        let model = SampleDisks.model()
        try await renderBoth(
            SettingsView(model: model),
            size: CGSize(width: 520, height: 430),
            named: "10-settings"
        )
    }

    @Test("about", .enabled(if: isEnabled))
    func aboutScreen() async throws {
        // SwiftPM's test runner has its own bundle, without the app version.
        let versionFile = URL(filePath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appending(path: "VERSION")
        let version = try String(contentsOf: versionFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let about = AboutView(version: version)
        let size = NSHostingView(rootView: about).fittingSize
        try await renderBoth(about, size: size, named: "05-about")
    }
}

extension ScreenshotTests {
    @Test("disk root and compact overview", .enabled(if: isEnabled))
    func rootScreen() async throws {
        let model = SampleDisks.model()
        model.disks[0].filesUpdatedAt = nil
        try await renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1120, height: 720),
            named: "29-root"
        )
        model.select(.disks)
        try await renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 900, height: 620),
            named: "30-compact"
        )
    }

    @Test("locked disk", .enabled(if: isEnabled))
    func lockedScreen() async throws {
        let model = SampleDisks.model(selecting: 2)
        try await renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 960, height: 640),
            named: "31-locked"
        )
    }

    @Test("your disks", .enabled(if: isEnabled))
    func disksScreen() async throws {
        let model = SampleDisks.model()
        model.disks[0].filesUpdatedAt = nil
        model.select(.disks)
        try await renderBoth(
            MainWindow(model: model),
            size: CGSize(width: 1120, height: 832),
            named: "01-your-disks"
        )
    }
}
