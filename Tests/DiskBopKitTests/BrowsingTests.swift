//
//  BrowsingTests.swift
//  DiskBopKitTests
//
//  What a click on a folder costs, end to end.
//
//  The scanner's figures are about reading a disk; this is about the thing
//  somebody does over and over, and it had never been measured. The answer
//  when it first was: the query behind a click is 0.02 ms and putting the
//  forty rows it returns on screen is a hundred and seven. Every figure here
//  is about the second half of that.
//
//      DISKBOP_BENCHMARK=1 swift test -c release --filter BrowsingTests
//

import AppKit
import SwiftUI
import Testing
@testable import DiskBopCore
@testable import DiskBopKit

@MainActor
@Suite("What a click costs", .serialized)
struct BrowsingTests {

    nonisolated static let isEnabled = ProcessInfo.processInfo.environment["DISKBOP_BENCHMARK"] != nil

    init() { ModelFixtures.useScratchHome() }

    private func milliseconds(_ work: () -> Void) -> Double {
        let started = DispatchTime.now()
        work()
        return Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1e6
    }

    private func report(_ label: String, _ elapsed: Double, budget: Double? = nil) {
        var line = String(format: "  %-34@ %7.2f ms", label as NSString, elapsed)
        if let budget {
            line += String(format: "  against %.0f  %@", budget, elapsed <= budget ? "✓" : "✗")
        }
        print(line)
    }

    /// A model showing one disk with an index of a given size.
    private func showing(_ entries: Int) -> (model: AppModel, disk: Disk) {
        let inventory = StartupTests.tree(entries: entries)
        let model = AppModel(settings: .temporary())
        let disk = ModelFixtures.mountedDisk(at: inventory.root, name: "Bench")
        disk.inventory = inventory
        disk.childIndex = ChildIndex(inventory)
        ModelFixtures.showing(disk, in: model)
        return (model, disk)
    }

    private func topFolders(of disk: Disk) -> [Int32] {
        guard let inventory = disk.inventory, let index = disk.childIndex else { return [] }
        return index.children(of: 0).filter { InventoryQuery.isNavigable($0, in: inventory) }
    }

    /// Hosts a view in a real window and hands back a way to settle it.
    ///
    /// A window rather than `ImageRenderer`, for the reason the screenshots
    /// give: a lazy container laid out without AppKit is empty, and measuring
    /// how long it takes to draw nothing is not a measurement.
    private func host(_ view: some View) -> (NSHostingView<some View>, () -> Double) {
        let sized = view.frame(width: 1_100, height: 760)
        let hosting = NSHostingView(rootView: sized)
        hosting.frame = CGRect(x: 0, y: 0, width: 1_100, height: 760)
        let window = NSWindow(
            contentRect: hosting.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        window.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        // SwiftUI schedules its own invalidation, so a body only runs once the
        // run loop has had a turn. That turn is the work being measured.
        return (hosting, { [window] in
            self.milliseconds {
                window.layoutIfNeeded()
                RunLoop.current.run(until: Date())
                hosting.layoutSubtreeIfNeeded()
            }
        })
    }

    @Test("the query behind one click", .enabled(if: Self.isEnabled))
    func queryPerClick() throws {
        for entries in [1_000_000, 3_000_000] {
            let (model, disk) = showing(entries)
            let target = try #require(topFolders(of: disk).first)
            let inventory = try #require(disk.inventory)
            let inner = try #require(
                disk.childIndex?.children(of: target)
                    .first { InventoryQuery.isNavigable($0, in: inventory) }
            )
            model.open(folder: target)
            model.open(folder: 0)

            print("\n  \(entries.formatted()) entries")
            report("clicking into a folder", milliseconds { model.open(folder: inner) }, budget: 1)
            report("going back up", milliseconds { model.goUp() }, budget: 1)
        }
    }

    /// The host lays out a real screenful of rows for each different folder.
    @Test("putting a folder's rows on screen", .enabled(if: Self.isEnabled))
    func rowCost() throws {
        let (model, disk) = showing(1_000_000)
        let inventory = try #require(disk.inventory)
        let folders = topFolders(of: disk)

        struct Rows: View {
            let model: AppModel
            let disk: Disk
            let inventory: Inventory
            @State var allowanceFor: String?
            @State var leftoversFor: LeftoverScan.App?
            var body: some View {
                ScrollView {
                    FileList(
                        model: model,
                        disk: disk,
                        inventory: inventory,
                        largest: 1,
                        allowanceFor: $allowanceFor,
                        leftoversFor: $leftoversFor
                    )
                }
            }
        }

        let (_, settle) = host(Rows(model: model, disk: disk, inventory: inventory))
        _ = settle()

        print("\n  the Files list, a million entries")
        for (step, node) in folders.prefix(4).enumerated() {
            model.open(folder: node)
            let elapsed = settle()
            report("click \(step + 1), \(model.results.nodes.count) rows", elapsed, budget: 33)
            model.open(folder: 0)
            _ = settle()
        }
    }

    /// Wait for the requested board even when it needed a background pass.
    /// Timing only the first turn can accidentally measure the progress indicator.
    @Test("putting a folder's columns on screen", .enabled(if: Self.isEnabled))
    func columnCost() async throws {
        let (model, disk) = showing(1_000_000)
        let inventory = try #require(disk.inventory)
        let folders = topFolders(of: disk)

        var presented: String?
        let (hosting, settle) = host(SpaceView(model: model, disk: disk, inventory: inventory) { key in
            presented = key
        })
        func awaitPresentation(_ node: Int32) async throws {
            let wanted = "\(inventory.revision)-\(node)-"
            let deadline = Date().addingTimeInterval(1)
            repeat {
                _ = settle()
                if presented?.hasPrefix(wanted) == true { break }
                try await Task.sleep(for: .milliseconds(1))
            } while Date() < deadline
            hosting.layoutSubtreeIfNeeded()
            #expect(presented?.hasPrefix(wanted) == true, "Wanted \(wanted), drew \(presented ?? "none")")
        }
        try await awaitPresentation(0)
        func show(_ node: Int32) async throws -> Double {
            let start = DispatchTime.now()
            model.open(folder: node)
            try await awaitPresentation(node)
            return Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6
        }

        print("\n  the Space screen, a million entries")
        // Out and back, which is the worst case: the root's column has to be
        // drawn again every time because the arrow through it moves.
        for (step, node) in folders.prefix(3).enumerated() {
            let elapsed = try await show(node)
            report("out and back, click \(step + 1)", elapsed, budget: 33)
            report("return to root \(step + 1)", try await show(0), budget: 33)
        }

        // And descending, which is what somebody actually does: every column
        // behind the new one is unchanged, handed back as the values it
        // already had, and left alone.
        var here = try #require(folders.first)
        for step in 0..<3 {
            let elapsed = try await show(here)
            report("descending, click \(step + 1)", elapsed, budget: 33)
            guard let next = disk.childIndex?.children(of: here)
                .first(where: { InventoryQuery.isNavigable($0, in: inventory) }) else { break }
            here = next
        }
    }

    /// Both passes behind the Space screen, without a view in the way.
    @Test("what the Space screen works out per click", .enabled(if: Self.isEnabled))
    func spacePasses() throws {
        for entries in [1_000_000, 3_000_000] {
            let (model, disk) = showing(entries)
            let inventory = try #require(disk.inventory)
            let children = model.childIndex(for: disk)
            let target = try #require(topFolders(of: disk).first)
            model.open(folder: target)

            print("\n  \(entries.formatted()) entries")
            let columns = milliseconds {
                _ = SpaceColumns.of(
                    trail: model.trail,
                    in: inventory,
                    children: children,
                    query: model.query
                )
            }
            let wholeDisk = milliseconds {
                _ = SpaceTrail.heaviest(under: 0, in: inventory, children: children)
            }
            let oneFolder = milliseconds {
                _ = SpaceTrail.heaviest(under: target, in: inventory, children: children)
            }
            report("the columns for the trail", columns, budget: 5)
            report("biggest files below the root", wholeDisk, budget: 60)
            report("biggest files below a folder", oneFolder, budget: 5)
        }
    }
}
