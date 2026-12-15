//
//  ReelTests.swift
//  DiskBopKitTests
//
//  The sentence the Reel exists to be able to say, and the promise that
//  choosing in one place and choosing in another are the same list.
//

import SwiftUI
import Testing
import DiskBopFixtures
@testable import DiskBopCore
@testable import DiskBopKit

@MainActor
@Suite("The Reel")
struct ReelTests {

    @Test("Media filters fit a compact window with any selection and seven-digit counts")
    func mediaFilterWidths() {
        let counts = Dictionary(uniqueKeysWithValues: MediaLens.allCases.map { ($0, 4_999_999) })
        for selected in MediaLens.allCases {
            let filters = MediaFilters(selected: selected, counts: counts) { _ in }
            let controller = NSHostingController(rootView: filters)
            for width: CGFloat in [480, 657, 877] {
                let fit = controller.sizeThatFits(in: CGSize(width: width, height: 100))
                #expect(fit.width > 0 && fit.width <= width)
                #expect(fit.height > 0 && fit.height <= 36)
            }
        }
    }

    @Test("An event states which file attributes matched on another disk")
    func theSentence() throws {
        let model = SampleDisks.model()
        let disk = try #require(model.selectedDisk)
        let inventory = try #require(disk.inventory)
        let set = ModelFixtures.mediaSet(on: disk, in: model)
        let events = MediaEvents.of(set, in: inventory, table: disk.mediaTable)
        let event = try #require(events.first { $0.grouping == .run })

        // Only the other disk needs a table, even when every item matches.
        disk.twins = nil
        let sentence = try #require(model.elsewhereSentence(for: event, on: disk))
        #expect(sentence.hasPrefix("\(event.count) of \(event.count) match by name, size and date on "))
        #expect(sentence.contains("last seen"))
    }

    @Test("Nothing is said when nothing matches")
    func silenceIsNotEvidence() throws {
        let model = SampleDisks.model()
        let disk = try #require(model.selectedDisk)
        let inventory = try #require(disk.inventory)
        // Every other disk forgets its file list, so there is nothing to
        // match against — and absence of a twin is not evidence of anything.
        for other in model.disks where other.identity != disk.identity {
            other.twins = nil
            other.inventory = nil
        }
        let set = ModelFixtures.mediaSet(on: disk, in: model)
        let events = MediaEvents.of(set, in: inventory, table: disk.mediaTable)
        let event = try #require(events.first)
        #expect(model.elsewhereSentence(for: event, on: disk) == nil)
    }

    @Test("A partial match reports both the number of matches and the total")
    func partial() throws {
        let model = SampleDisks.model()
        let disk = try #require(model.selectedDisk)
        let inventory = try #require(disk.inventory)
        let other = try #require(model.disks.first { $0.identity != disk.identity && $0.twins != nil })

        // The other disk keeps only some of it.
        let theirs = try #require(other.inventory)
        var trimmed = theirs
        for node in 1..<trimmed.count where trimmed.name(of: node).hasPrefix("IMG_22") {
            trimmed.modified[node] += 9_999
        }
        other.twins = Twins.Table(
            of: trimmed,
            disk: other.identity,
            diskName: other.volume.name,
            lastSeen: other.lastSeen
        )

        let set = ModelFixtures.mediaSet(on: disk, in: model)
        let events = MediaEvents.of(set, in: inventory, table: disk.mediaTable)
        let event = try #require(events.first { $0.grouping == .run })
        let sentence = try #require(model.elsewhereSentence(for: event, on: disk))
        let matched = event.nodes.filter { !inventory.name(of: Int($0)).hasPrefix("IMG_22") }.count
        #expect(matched > 0 && matched < event.count)
        #expect(sentence.hasPrefix("\(matched) of \(event.count) match"))
        #expect(sentence.contains("by name, size and date"))
    }

    @Test("Choosing in Sift and ticking in the grid are the same list")
    func oneSelection() throws {
        let model = SampleDisks.model()
        let disk = try #require(model.selectedDisk)
        let inventory = try #require(disk.inventory)
        let set = ModelFixtures.mediaSet(on: disk, in: model)
        let first = try #require(set.items.first?.node)
        let second = try #require(set.items.dropFirst().first?.node)

        // The grid's checkbox.
        model.review.toggle(node: first, in: inventory)
        // What Space does in Sift is the same call on the same list.
        model.sift(set.items.map(\.node), on: disk)
        model.review.toggle(node: second, in: inventory)

        #expect(model.review.count == 2)
        #expect(model.review.contains(node: first, in: inventory))
        #expect(model.review.contains(node: second, in: inventory))
    }

    @Test("Marking something as looked at is a fact about attention, not the file")
    func lookedAt() throws {
        let model = SampleDisks.model()
        let disk = try #require(model.selectedDisk)
        let inventory = try #require(disk.inventory)
        let set = ModelFixtures.mediaSet(on: disk, in: model)
        let node = try #require(set.items.first?.node)
        let id = inventory.fileID[Int(node)]

        model.markLookedAt(node, on: disk)
        #expect(disk.mediaTable[id]?.wasLookedAt == true)

        // The lens that uses it excludes it, and nothing else changed.
        var query = MediaQuery()
        query.lens = .notLookedAt
        let after = ModelFixtures.mediaSet(on: disk, in: model).run(query, in: inventory)
        #expect(!after.items.contains { $0.node == node })
        #expect(inventory.allocatedSize[Int(node)] > 0)

        // And it can be taken back.
        model.markLookedAt(node, on: disk, at: nil)
        #expect(disk.mediaTable[id]?.wasLookedAt == false)
    }
}

@MainActor
@Suite("Sifting")
struct SiftTests {

    /// Sift, opened on a burst, with everything a test needs to ask about it.
    private struct Open {
        let model: AppModel
        let disk: Disk
        let stacks: [MediaGrouping.Stack]
    }

    private func opened() throws -> Open {
        let model = SampleDisks.model()
        let disk = try #require(model.selectedDisk)
        let inventory = try #require(disk.inventory)
        let set = ModelFixtures.mediaSet(on: disk, in: model)
        var query = MediaQuery()
        query.lens = .bursts
        let results = set.run(query, in: inventory)
        model.sift(results.items.map(\.node), on: disk, stacks: results.stacks)
        return Open(model: model, disk: disk, stacks: results.stacks)
    }

    @Test("The stack button chooses the others and never the one on screen")
    func theOthers() throws {
        let open = try opened()
        let model = open.model
        let inventory = try #require(open.disk.inventory)
        let stack = try #require(open.stacks.first)
        let onScreen = try #require(stack.members.first)
        let others = stack.members.filter { $0 != onScreen }

        model.choose(others, on: open.disk)

        #expect(model.review.count == others.count)
        #expect(!model.review.contains(node: onScreen, in: inventory))
        for node in others {
            #expect(model.review.contains(node: node, in: inventory))
        }
    }

    @Test("Leaving keeps what was chosen")
    func leavingKeepsTheList() throws {
        let open = try opened()
        let model = open.model
        let inventory = try #require(open.disk.inventory)
        let node = try #require(model.sift.nodes.first)
        model.review.toggle(node: node, in: inventory)

        model.leaveSift()

        #expect(model.sift.nodes.isEmpty)
        #expect(model.sift.stacks.isEmpty)
        #expect(model.review.contains(node: node, in: inventory))
    }
}

@MainActor
@Suite("Duplicates on a disk")
struct DuplicateAppTests {

    @Test("Keeping one chooses the others, and never the one kept")
    func keepingOne() throws {
        let model = SampleDisks.model()
        let disk = try #require(model.selectedDisk)
        let inventory = try #require(disk.inventory)
        let nodes = Array(model.results.nodes.prefix(3))
        let group = Duplicates.Group(nodes: nodes, bytes: 1_000, sharingStorage: [])

        let kept = try #require(nodes.first)
        model.chooseOthers(in: group, keeping: kept, on: disk)

        #expect(model.review.count == nodes.count - 1)
        #expect(!model.review.contains(node: kept, in: inventory))
        for other in nodes.dropFirst() {
            #expect(model.review.contains(node: other, in: inventory))
        }
    }

    @Test("A map is never read, whatever it lists")
    func notForAMap() async throws {
        let model = SampleDisks.model()
        model.adopt(SampleDisks.map())
        let disk = try #require(model.selectedDisk)
        #expect(!model.canFindDuplicates(on: disk))
        let work = await model.duplicateWork(for: disk)
        #expect(work.files >= 0)
    }

    @Test("Nor is a disk that is not plugged in")
    func notWhenDisconnected() throws {
        let model = SampleDisks.model(selecting: 3)
        let disk = try #require(model.selectedDisk)
        #expect(!disk.volume.isMounted)
        #expect(!model.canFindDuplicates(on: disk))
    }

    @Test("A report from an older index says it is out of date")
    func staleReport() throws {
        let model = SampleDisks.model()
        let disk = try #require(model.selectedDisk)
        let inventory = try #require(disk.inventory)

        var report = Duplicates.Report()
        report.groups = [Duplicates.Group(nodes: [1, 2], bytes: 100, sharingStorage: [])]
        disk.duplicates = report
        disk.duplicatesOfIndex = inventory.generation
        #expect(!model.duplicatesAreStale(on: disk))

        // The disk was read again. This used to compare entry counts, and two
        // states of an index share those all the time — a file added and one
        // removed, or a rescan of a tree nobody touched. A report is a list of
        // node numbers, so shown as current against different numbering
        // "Keep this one" would choose somebody else's files.
        let rescanned = try #require(Inventory.empty(root: inventory.root) as Inventory?)
        #expect(rescanned.generation != inventory.generation)
        disk.duplicatesOfIndex = rescanned.generation
        #expect(model.duplicatesAreStale(on: disk))
    }

    /// Sift is a list of node numbers and nothing else, and it was cleared
    /// only by pressing Done. A rescan finishing underneath somebody left it
    /// pointing at whatever happened to be at those numbers afterwards — and
    /// at a compacted index, past the end of it.
    @MainActor
    @Test("Sift does not outlive the numbering it was opened on")
    func siftLeavesWhenTheIndexIsRenumbered() throws {
        let model = SampleDisks.model()
        let disk = try #require(model.selectedDisk)
        let inventory = try #require(disk.inventory)

        let nodes = Array((1..<min(inventory.count, 5)).map(Int32.init))
        model.sift(nodes, on: disk)
        #expect(!model.sift.nodes.isEmpty)

        // Still the same index: nothing happens.
        model.leaveSiftIfRenumbered(disk)
        #expect(!model.sift.nodes.isEmpty)

        // The disk was read again, so every node number moved.
        disk.inventory = Inventory.empty(root: inventory.root)
        model.leaveSiftIfRenumbered(disk)
        #expect(model.sift.nodes.isEmpty)
    }

    /// Reading dates opens files, which is one of the three things DiskBop
    /// does to a file's contents at all. The sheet is filled in from node
    /// numbers and the button is pressed later, so a rescan in between would
    /// turn those numbers into somebody else's paths — and it would open
    /// those instead.
    @MainActor
    @Test("reading dates does nothing if the disk was read again first")
    func readingDatesRefusesADifferentIndex() async throws {
        let model = SampleDisks.model()
        let disk = try #require(model.selectedDisk)
        let inventory = try #require(disk.inventory)
        let children = ChildIndex(inventory)
        let set = MediaSet.of(inventory, children: children, table: disk.mediaTable)
        #expect(!set.items.isEmpty)
        #expect(set.generation == inventory.generation)

        // The index these node numbers came from is gone.
        let outcome = await model.readDates(
            for: disk, items: set.items, generation: set.generation &+ 1
        ) { _ in }
        #expect(outcome.reads.isEmpty)
        #expect(outcome.failed == 0)
        #expect(outcome.skippedCloudOnly == 0)
    }

    /// The Reel rebuilds its set, its roll, every lens's count and its events
    /// together — about a tenth of a second at a hundred thousand photos, on
    /// the thread that draws. It was keyed on `filesUpdatedAt`, so a build log
    /// being written in a folder nobody is looking at rebuilt the whole screen.
    @MainActor
    @Test("a file that is not a photo does not rebuild the Reel")
    func onlyMediaChangesRebuildTheReel() async throws {
        var fixture = try FixtureTree(name: "reel-rebuild")
        defer { fixture.remove() }
        try fixture.file("holiday.jpg", bytes: 40_000)
        try fixture.file("build.log", bytes: 4_000)

        let model = AppModel(settings: .temporary())
        let disk = ModelFixtures.mountedDisk(at: fixture.root, name: "Audit reel rebuild")
        ModelFixtures.showing(disk, in: model)
        await model.scan(disk)
        #expect(disk.mediaUpdatedAt == nil)

        // Something changed that the Reel has no interest in.
        await model.refreshMedia(
            for: disk,
            changed: [fixture.root.appending(path: "build.log").path(percentEncoded: false)]
        )
        #expect(disk.mediaUpdatedAt == nil, "a log file rebuilt the whole screen")

        // And something it does.
        await model.refreshMedia(
            for: disk,
            changed: [fixture.root.appending(path: "holiday.jpg").path(percentEncoded: false)]
        )
        #expect(disk.mediaUpdatedAt != nil)
    }
}
