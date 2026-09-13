//
//  DiskCardTests.swift
//  DiskBopKitTests
//
//  A disk card is the way into the disk it shows, wherever it is shown. These
//  are the two halves of that: what opening one does — including for the disks
//  whose cards have least to say — and where the arrow keys go.
//

import Foundation
import Testing
@testable import DiskBopCore
@testable import DiskBopKit

@MainActor
@Suite("Disk cards")
struct DiskCardTests {

    // MARK: - What a card opens

    @Test("A card opens the disk it shows")
    func aCardOpensItsDisk() throws {
        let model = SampleDisks.model()
        model.select(.disks)
        let disk = try #require(model.disks.first { $0.inventory != nil })

        model.open(disk: disk)

        #expect(model.route == .disk(disk.identity))
    }

    /// The disk whose button reads "Check files" rather than "See files". Its
    /// card has nothing to show yet, which is exactly why clicking it has to
    /// land somewhere: that screen is where checking is offered.
    @Test("A disk with no file list opens anyway")
    func aDiskWithNoIndexOpens() throws {
        let model = SampleDisks.model()
        model.select(.disks)
        let disk = try #require(
            model.disks.first { $0.inventory == nil && $0.volume.isMounted }
        )

        model.open(disk: disk)

        #expect(model.route == .disk(disk.identity))
    }

    @Test("A locked disk opens anyway")
    func aLockedDiskOpens() throws {
        let model = SampleDisks.model()
        model.select(.disks)
        let disk = try #require(model.disks.first { $0.state == .locked })

        model.open(disk: disk)

        // Nothing is claimed about it on the way in, and the screen says why.
        #expect(model.route == .disk(disk.identity))
        #expect(disk.inventory == nil)
    }

    @Test("A card in the drawer opens the same way")
    func aDrawerCardOpensItsDisk() throws {
        let model = SampleDisks.model()
        model.select(.drawer)
        let disk = try #require(model.drawerDisks.first { $0.inventory != nil })

        model.open(disk: disk)

        #expect(model.route == .disk(disk.identity))
    }

    @Test("A disk in the drawer with nothing saved for it opens too")
    func aDrawerCardWithNoIndexOpens() throws {
        let model = SampleDisks.model()
        model.select(.drawer)
        let disk = try #require(model.drawerDisks.first { $0.inventory == nil })

        model.open(disk: disk)

        #expect(model.route == .disk(disk.identity))
    }

    // MARK: - Where the arrow keys go

    /// Six cards in rows of three, which is the shape the moving has to cope
    /// with: a step along a row and a step between rows are different numbers.
    private let cards = (1...6).map { VolumeIdentity(uuid: "disk-\($0)") }

    @Test("Left and right step a card, up and down step a row")
    func arrowsWalkTheGrid() {
        var focus = CardFocus(identity: cards[0])

        focus.move(by: 1, over: cards)
        #expect(focus.identity == cards[1])

        focus.move(by: 3, over: cards)
        #expect(focus.identity == cards[4])

        focus.move(by: -3, over: cards)
        #expect(focus.identity == cards[1])

        focus.move(by: -1, over: cards)
        #expect(focus.identity == cards[0])
    }

    @Test("The first press lands on an end rather than in the middle")
    func theFirstPress() {
        var forwards = CardFocus()
        forwards.move(by: 1, over: cards)
        #expect(forwards.identity == cards[0])

        var backwards = CardFocus()
        backwards.move(by: -1, over: cards)
        #expect(backwards.identity == cards[5])
    }

    @Test("The ends hold rather than wrapping round")
    func theEndsHold() {
        var focus = CardFocus(identity: cards[1])

        // Up from the top row stays in the top row. Wrapping to the bottom of
        // the grid instead loses where somebody was.
        focus.move(by: -3, over: cards)
        #expect(focus.identity == cards[0])

        focus.move(by: -1, over: cards)
        #expect(focus.identity == cards[0])

        focus.identity = cards[4]
        focus.move(by: 3, over: cards)
        #expect(focus.identity == cards[5])
    }

    @Test("A card that has gone takes the keyboard back to an end")
    func aCardThatIsNoLongerThere() {
        var focus = CardFocus(identity: VolumeIdentity(uuid: "unplugged"))

        focus.move(by: 1, over: cards)

        #expect(focus.identity == cards[0])
    }

    @Test("An empty grid has nothing to focus")
    func anEmptyGrid() {
        var focus = CardFocus(identity: cards[0])

        focus.move(by: 1, over: [])

        #expect(focus.identity == nil)
    }

    @Test("How many cards fit across is measured, not assumed")
    func columnsAcrossTheGrid() {
        // The window the screens are rendered at: 1120 wide, less 28 of
        // padding on each side. Three cards need 1116 and do not fit.
        #expect(CardLayout.columns(across: 1120 - 56) == 2)
        #expect(CardLayout.columns(across: 1_494) == 4)
        // Narrower than one card is still one card, never none.
        #expect(CardLayout.columns(across: 200) == 1)
        #expect(CardLayout.columns(across: 0) == 1)
    }

    /// A scan that stopped at the limit is a real index of part of a disk, and
    /// the one thing somebody must be able to find out is that it stopped —
    /// said in the number they would recognise from the setting they would
    /// have to change. The app used to throw the whole result away and show an
    /// empty window with no error at all.
    @Test("a scan that stopped at the limit says so, in the number and the place")
    func stoppingAtTheLimitIsSaid() throws {
        let root = URL(filePath: "/Volumes/Enormous")
        let disk = ModelFixtures.mountedDisk(at: root, name: "Enormous")
        disk.inventory = Inventory.empty(root: root)
        #expect(disk.scopeNote == nil || disk.scopeNote?.contains("stopped at") == false)

        disk.stoppedAtEntryLimit = true
        let note = try #require(disk.scopeNote)
        #expect(note.contains("stopped at"))
        #expect(note.contains("Settings"))
    }
}
