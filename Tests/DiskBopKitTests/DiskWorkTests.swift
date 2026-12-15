//
//  DiskWorkTests.swift
//  DiskBopKitTests
//

import Testing
@testable import DiskBopCore
@testable import DiskBopKit

@MainActor
@Suite("Letting go of a disk")
struct DiskWorkTests {

    /// "Unplugging a disk lets go of everything" was three things short of
    /// true: the scan, the watcher and the grant were handed back, and a
    /// duplicates pass reading gigabytes, a read of file headers, and a copy
    /// off the disk all carried on against a path that no longer existed.
    @Test("everything reading a disk stops when the disk goes")
    func losingADiskStopsWhatWasReadingIt() {
        var work = DiskWork()
        let here = VolumeIdentity(uuid: "went-away")
        let elsewhere = VolumeIdentity(uuid: "still-here")

        let duplicates = work.begin(ScanToken(), on: here)
        let dates = work.begin(ScanToken(), on: here)
        let other = work.begin(ScanToken(), on: elsewhere)
        #expect(work.isWorking(on: here))

        work.stopEverything(on: here)

        #expect(duplicates.isCancelled)
        #expect(dates.isCancelled)
        #expect(!work.isWorking(on: here))

        // And nothing else is disturbed: a scan of one disk is not stopped by
        // another being unplugged.
        #expect(!other.isCancelled)
        #expect(work.isWorking(on: elsewhere))
    }

    /// A job that finished is not a job to cancel, and leaving it registered
    /// would make `isWorking` answer yes forever.
    @Test("a job that has finished is forgotten")
    func finishedWorkIsForgotten() {
        var work = DiskWork()
        let disk = VolumeIdentity(uuid: "finished")
        let token = work.begin(ScanToken(), on: disk)
        work.end(token, on: disk)
        #expect(!work.isWorking(on: disk))

        work.stopEverything(on: disk)
        #expect(!token.isCancelled)
    }

    /// Unplugging a disk nothing was doing anything with is not an error.
    @Test("a disk with nothing running is left alone")
    func quietDiskIsFine() {
        var work = DiskWork()
        work.stopEverything(on: VolumeIdentity(uuid: "quiet"))
        #expect(!work.isWorking(on: VolumeIdentity(uuid: "quiet")))
    }
}
