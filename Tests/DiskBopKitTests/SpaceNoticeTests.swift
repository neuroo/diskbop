//
//  SpaceNoticeTests.swift
//  DiskBopKitTests
//

import Foundation
import Testing
import DiskBopCore
@testable import DiskBopKit

@MainActor
@Suite("Proactive space checks", .serialized)
struct SpaceNoticeTests {
    private let start = Date(timeIntervalSinceReferenceDate: 700_000_000)
    private let disk = Disk(volume: ModelFixtures.volume(UUID().uuidString, at: URL(filePath: "/")))
    private let model = AppModel(settings: .temporary())

    init() {
        ModelFixtures.useScratchHome()
        disk.isWatching = true
        model.settings.keepsHistory = false
        ModelFixtures.showing(disk, in: model)
    }

    private func reading(_ free: Int64, seconds: Double = 0, total: Int64 = 10_000) -> CapacityReading {
        CapacityReading(
            total: total,
            available: free,
            purgeable: 1_000,
            metric: .available,
            readAt: start.addingTimeInterval(seconds)
        )
    }

    @Test("Warnings start off, work on the first reading, and need no disk access")
    func firstReading() throws {
        var notices: [SpaceNotice] = []
        model.postSpaceNotice = { notices.append($0) }
        #expect(!model.settings.notifiesWhenLow)
        #expect(!model.settings.notifiesWhenFillingFast)
        model.settings.notifiesWhenLow = true
        model.record(reading(0), for: disk)
        let notice = try #require(notices.first)
        #expect(notices.count == 1)
        #expect(notice.reason == .lowSpace)
        #expect(notice.identity == disk.identity)
        #expect(notice.body.contains("10%"))
        #expect(disk.weather.band == .unknown)
        #expect(disk.accessURL == nil)
        #expect(disk.inventory == nil)
        #expect(disk.watcher == nil)
        model.openChanges(forDiskWithIdentity: notice.identity)
        #expect(model.selectedDisk === disk)
        #expect(model.tab == .space)
    }

    @Test("Less than 10% is strict and a brief fall between stored samples is still reported")
    func thinning() {
        var notices: [SpaceNotice] = []
        model.postSpaceNotice = { notices.append($0) }
        model.record(reading(900), for: disk)
        model.settings.notifiesWhenLow = true
        model.record(reading(-1, seconds: 1), for: disk)
        model.record(reading(0, seconds: 2, total: 0), for: disk)
        model.record(reading(1_000, seconds: 3), for: disk)
        #expect(notices.isEmpty)
        model.record(reading(999, seconds: 4), for: disk)
        #expect(notices.count == 1)
        #expect(disk.capacityLog.points.count == 1)
    }

    @Test("A saved record preserves the quiet period across relaunch and reconnect")
    func persistence() throws {
        var notices: [SpaceNotice] = []
        model.postSpaceNotice = { notices.append($0) }
        model.settings.notifiesWhenLow = true
        model.record(reading(10), for: disk)
        let saved = try JSONEncoder().encode(DiskRecord(disk))
        let restored = try JSONDecoder().decode(DiskRecord.self, from: saved).rememberedDisk()
        #expect(restored.lastLowSpaceNotice == start)
        let period = Notices.quietPeriod
        model.record(reading(4, seconds: period), for: restored)
        #expect(notices.count == 1)
        restored.volume = disk.volume
        model.record(reading(8, seconds: period - 1), for: restored)
        #expect(notices.count == 1)
        model.record(reading(7, seconds: period), for: restored)
        #expect(notices.count == 2)
        restored.isWatching = false
        model.record(reading(6, seconds: 2 * period), for: restored)
        #expect(notices.count == 2)
    }

    @Test("A downward trend crosses the confirmed threshold with more than 10% still free")
    func preemptive() {
        var notices: [SpaceNotice] = []
        model.postSpaceNotice = { notices.append($0) }
        model.settings.notifiesWhenFillingFast = true
        model.settings.notifiesWhenLow = true
        for index in 0...27 {
            model.record(reading(6_000 - Int64(index * 130), seconds: Double(index * 3_600)), for: disk)
        }
        #expect(disk.weather.band == .fillingFast)
        #expect(notices.map(\.reason) == [.fillingFast])
        model.record(reading(10, seconds: 28 * 3_600), for: disk)
        #expect(notices.count == 1)
        #expect(DiskRecord(disk).lastFillingFastNotice != nil)
    }
}
