//
//  ActivityRingTests.swift
//  DiskBopCoreTests
//

import Foundation
import Testing
@testable import DiskBopCore

@Suite("Right now")
struct ActivityRingTests {

    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let mib = Int64(1_048_576)

    @Test("Small changes are never worth a strip")
    func belowTheThreshold() {
        var ring = ActivityRing()
        ring.append(["/d/Downloads": 40 * mib], at: now)
        #expect(ring.entries(under: "/d", now: now).isEmpty)
        #expect(ActivityRing.sentence(ring.entries(under: "/d", now: now), now: now) == nil)
    }

    @Test("What grew is named, with how long it has been going")
    func aboveTheThreshold() {
        var ring = ActivityRing()
        ring.append(["/d/Downloads/part": 900 * mib], at: now.addingTimeInterval(-300))
        ring.append(["/d/Downloads/part": 1_200 * mib], at: now.addingTimeInterval(-60))
        ring.append(["/d/Library/Caches": 300 * mib], at: now.addingTimeInterval(-30))

        let entries = ring.entries(under: "/d", now: now)
        #expect(entries.map(\.name) == ["Downloads", "Library"])
        let sentence = ActivityRing.sentence(entries, now: now)
        let expected = "Right now: Downloads +\(ByteText.short(2_100 * mib)) in the last 5 min"
            + " · Library +\(ByteText.short(300 * mib))"
        #expect(sentence == expected)
    }

    @Test("Shrinking says so, with a minus sign")
    func shrinking() {
        var ring = ActivityRing()
        ring.append(["/d/Footage": -4_000 * mib], at: now)
        let sentence = ActivityRing.sentence(ring.entries(under: "/d", now: now), now: now)
        #expect(sentence?.contains("Footage −\(ByteText.short(4_000 * mib))") == true)
    }

    @Test("Ten minutes later it is not right now any more")
    func theWindowCloses() {
        var ring = ActivityRing()
        ring.append(["/d/Downloads": 900 * mib], at: now.addingTimeInterval(-700))
        #expect(ring.entries(under: "/d", now: now).isEmpty)
        // And the next append forgets it rather than letting it pile up.
        ring.append(["/d/Other": 1], at: now)
        #expect(ring.entries(under: "/d", now: now.addingTimeInterval(-700)).isEmpty)
    }

    @Test("Only what is under the location being looked at counts")
    func scoped() {
        var ring = ActivityRing()
        ring.append(["/d/Footage/Reels": 900 * mib, "/d/Archives": 900 * mib], at: now)
        #expect(ring.entries(under: "/d/Footage", now: now).map(\.name) == ["Reels"])
        // A sibling whose path merely starts with the same letters is not in.
        #expect(ring.entries(under: "/d/Foot", now: now).isEmpty)
    }
}
