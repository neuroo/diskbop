//
//  AllowanceAppTests.swift
//  DiskBopKitTests
//

import Foundation
import Testing
@testable import DiskBopCore
@testable import DiskBopKit

@MainActor
@Suite("Allowances on a disk")
struct AllowanceAppTests {

    private func disk(of model: AppModel) throws -> Disk {
        let disk = try #require(model.selectedDisk)
        if disk.childIndex == nil, let inventory = disk.inventory {
            disk.childIndex = ChildIndex(inventory)
        }
        return disk
    }

    @Test("An allowance is measured against what the folder holds now")
    func readings() throws {
        let model = SampleDisks.model()
        let disk = try disk(of: model)
        let inventory = try #require(disk.inventory)
        let footage = try #require(
            model.results.nodes.first { inventory.name(of: Int($0)) == "Footage" }
        )
        let path = inventory.path(of: Int(footage))

        model.setAllowance(1_073_741_824, forPath: path, on: disk)
        let reading = try #require(model.allowanceReading(forNode: footage, on: disk))
        #expect(reading.isOver)
        #expect(Allowances.cardLine(disk.allowanceReadings)?.hasPrefix("Footage is over") == true)

        model.setAllowance(nil, forPath: path, on: disk)
        #expect(disk.allowances.isEmpty)
        #expect(Allowances.cardLine(disk.allowanceReadings) == nil)
    }

    @Test("Twenty per disk, and no more")
    func theCap() throws {
        let model = SampleDisks.model()
        let disk = try disk(of: model)
        for index in 0..<(Allowances.maximumPerDisk + 5) {
            model.setAllowance(1_000, forPath: "/made/up/\(index)", on: disk)
        }
        #expect(disk.allowances.count == Allowances.maximumPerDisk)
    }

    @Test("A folder sitting on its line is told about once")
    func toldOnce() throws {
        let model = SampleDisks.model()
        let disk = try disk(of: model)
        let inventory = try #require(disk.inventory)
        let footage = try #require(
            model.results.nodes.first { inventory.name(of: Int($0)) == "Footage" }
        )
        model.setAllowance(1_024, forPath: inventory.path(of: Int(footage)), on: disk)

        model.checkAllowances(for: disk)
        #expect(disk.overAllowances.count == 1)
        let firstNotice = disk.lastAllowanceNotice

        // Nothing changed, so nothing is said again.
        model.checkAllowances(for: disk)
        #expect(disk.lastAllowanceNotice == firstNotice)
    }
}

@MainActor
@Suite("What an encrypted disk leaves behind")
struct EncryptedHistoryTests {

    /// Rule 6: nothing about an encrypted disk's files is ever written down.
    /// Not its index, not its history, not its capacity readings, not what
    /// Spotlight said about its photos.
    @Test("A day of readings leaves no capacity log")
    func noCapacityLog() throws {
        let model = SampleDisks.model()
        let disk = try #require(model.disks.first { $0.volume.isEncrypted })

        // A day of readings, five minutes apart, which is what a day of being
        // plugged in looks like.
        var moment = Date().addingTimeInterval(-86_400)
        while moment <= Date() {
            model.record(
                CapacityReading(
                    total: 1_000_000_000_000,
                    available: 400_000_000_000,
                    purgeable: nil,
                    metric: .available,
                    readAt: moment
                ),
                for: disk
            )
            moment = moment.addingTimeInterval(300)
        }

        // Kept in memory, so the card can still say something while it is
        // unlocked…
        #expect(!disk.capacityLog.isEmpty)
        // …and nowhere else.
        let file = try #require(HistoryStore.capacityLogFile(for: disk.identity))
        #expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
        let index = try #require(AppSupport.indexFile(for: disk.identity.rawValue))
        #expect(!FileManager.default.fileExists(atPath: index.path(percentEncoded: false)))
    }

    @Test("Its history lives in a memory ring of seven days")
    func sevenInMemory() throws {
        let model = SampleDisks.model()
        let disk = try #require(model.disks.first { $0.volume.isEncrypted })
        disk.inventory = SampleDisks.inventory()

        for day in 0..<12 {
            disk.lastSnapshotDay = nil
            model.captureSnapshotIfNeeded(
                for: disk,
                now: Date().addingTimeInterval(-Double(11 - day) * 86_400)
            )
        }
        #expect(disk.memorySnapshots.count == 7)

        let days = try #require(AppSupport.directory())
            .appending(path: "History/\(disk.identity.rawValue)")
        #expect(!FileManager.default.fileExists(atPath: days.path(percentEncoded: false)))
    }
}
