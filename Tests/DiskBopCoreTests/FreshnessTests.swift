//
//  FreshnessTests.swift
//  DiskBopCoreTests
//

import Foundation
import Testing
@testable import DiskBopCore

@Suite("Freshness and identity")
struct FreshnessTests {

    private func phrase(secondsAgo: TimeInterval) -> String {
        let now = Date()
        return Freshness(since: now.addingTimeInterval(-secondsAgo), now: now).phrase
    }

    @Test("an age is said the way a person would say it")
    func phrasing() {
        #expect(phrase(secondsAgo: 0) == "just now")
        #expect(phrase(secondsAgo: 30) == "just now")
        #expect(phrase(secondsAgo: 60) == "1 min ago")
        #expect(phrase(secondsAgo: 8 * 60) == "8 min ago")
        #expect(phrase(secondsAgo: 3600) == "an hour ago")
        #expect(phrase(secondsAgo: 5 * 3600) == "5 hours ago")
        #expect(phrase(secondsAgo: 86_400) == "yesterday")
        #expect(phrase(secondsAgo: 3 * 86_400) == "3 days ago")
        #expect(Freshness.never.phrase == "not yet")
    }

    @Test("a clock that went backwards does not produce a reading from the future")
    func clockSkew() {
        let now = Date()
        // A reading stamped ahead of now — a clock change, or a file from a
        // Mac in another time zone — is "just now", never "-3 min ago".
        #expect(Freshness(since: now.addingTimeInterval(600), now: now) == .moments)
    }

    @Test("a disk with a UUID is remembered by it, and one without says so")
    func identityStability() {
        let stable = VolumeIdentity(uuid: "DDC7B533-2B21-4E66-9A1F-000000000000")
        #expect(stable.isStable)

        // Without a UUID the best available is a name and a creation date, and
        // that is marked unstable rather than quietly trusted: renaming such a
        // disk makes DiskBop forget it, which is better than confusing it with
        // a different disk of the same name.
        let created = Date(timeIntervalSinceReferenceDate: 700_000_000)
        let weak = VolumeIdentity(name: "Backup", created: created)
        #expect(!weak.isStable)
        #expect(weak == VolumeIdentity(name: "Backup", created: created))
        #expect(weak != VolumeIdentity(name: "Backup", created: nil))
        #expect(weak != VolumeIdentity(name: "Backup 2", created: created))
    }

    @Test("an identity survives being written down and read back")
    func identityRoundTrips() throws {
        let identity = VolumeIdentity(uuid: "ABC-123")
        let data = try JSONEncoder().encode(identity)
        #expect(try JSONDecoder().decode(VolumeIdentity.self, from: data) == identity)
    }

    @Test("a capacity reading describes itself consistently")
    func capacityArithmetic() {
        let reading = CapacityReading(
            total: 256_000_000_000,
            available: 18_400_000_000,
            purgeable: 4_000_000_000,
            metric: .available,
            readAt: Date()
        )
        #expect(reading.used == 237_600_000_000)
        #expect(reading.usedFraction > 0.92 && reading.usedFraction < 0.93)
        #expect(reading.isLow)

        // A disk whose total is unknown is not a full disk, and its bar must
        // not be drawn as one.
        let unknown = CapacityReading(
            total: 0, available: 0, purgeable: nil, metric: .available, readAt: Date()
        )
        #expect(unknown.usedFraction == 0)
        #expect(!unknown.isLow)
    }

    @Test("sizes are written in the units the filesystem works in")
    func byteText() {
        // Numbers, not words: "Zero KB" beside "8.2 GiB" reads like a bug.
        #expect(ByteText.short(0) == "0 bytes")
        #expect(ByteText.short(999) == "999 bytes")

        // Powers of 1024, spelled so. Every figure in this app comes from a
        // block count, and reporting block counts in decimal units means the
        // numbers on screen never add up against the ones underneath.
        #expect(ByteText.short(1024).hasSuffix(" KiB"))
        #expect(ByteText.short(512 * 1024).hasPrefix("512"))
        #expect(ByteText.short(1024 * 1024).hasSuffix(" MiB"))
        #expect(ByteText.short(1024 * 1024 * 1024).hasSuffix(" GiB"))
        #expect(ByteText.short(1024 * 1024 * 1024 * 1024).hasSuffix(" TiB"))

        // One decimal below a hundred, none above it.
        #expect(ByteText.short(8_800_000_000).hasSuffix(" GiB"))
        #expect(ByteText.short(8_800_000_000).contains("8"))
        #expect(!ByteText.short(734_003_200_000).contains("."))

        #expect(ByteText.atLeast(1024 * 1024).hasPrefix("at least "))
    }
}
