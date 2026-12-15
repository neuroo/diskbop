//
//  AgentUpkeepTests.swift
//  DiskBopCoreTests
//
//  The rules that decide what the background agent may touch, and the one it
//  has to obey to avoid feeding itself work forever.
//

import Foundation
import Testing
@testable import DiskBopCore

@Suite("Agent upkeep")
struct AgentUpkeepTests {

    private func record(
        _ name: String,
        watching: Bool = true,
        encrypted: Bool = false,
        bookmark: Data? = Data([1, 2, 3])
    ) -> DiskRecord {
        DiskRecord(
            identity: VolumeIdentity(uuid: name),
            name: name,
            subtitle: "External SSD",
            mediaKind: .solidState,
            isEncrypted: encrypted,
            capacity: nil,
            lastSeen: Date(),
            filesUpdatedAt: nil,
            isWatching: watching,
            bookmark: bookmark,
            offloadBookmark: nil,
            note: nil,
            allowances: nil
        )
    }

    // MARK: - What the agent may take up

    @Test("an encrypted disk is never kept current in the background")
    func encryptedDisksAreNeverTakenUp() {
        // Rule 6: an encrypted disk's index is names in the clear and never
        // reaches a file, so there is nothing on disk for a headless process
        // to bring up to date — and a status entry for one would name a disk
        // whose contents are supposed to be unreadable once it locks.
        let locked = record("Vault", encrypted: true)
        #expect(!locked.isKeptCurrentInBackground)

        let status = AgentStatus(
            pid: 1,
            writtenAt: Date(),
            disks: [record("Studio"), locked]
                .filter(\.isKeptCurrentInBackground)
                .map { AgentStatus.DiskEntry(identity: $0.identity) }
        )
        #expect(status.entry(for: locked.identity) == nil)
        #expect(status.entry(for: VolumeIdentity(uuid: "Studio")) != nil)
    }

    @Test("a disk nobody watches is not the agent's business either")
    func unwatchedDisksAreNotTakenUp() {
        #expect(!record("Attic", watching: false).isKeptCurrentInBackground)
    }

    @Test("and neither is one with no bookmark to get back into")
    func disksWithoutABookmarkAreNotTakenUp() {
        // The open panel is the grant and this process has no window to show
        // one in, so without a bookmark there is simply no way in.
        #expect(!record("Shed", bookmark: nil).isKeptCurrentInBackground)
    }

    @Test("an ordinary watched disk is")
    func watchedDisksAreTakenUp() {
        #expect(record("Studio").isKeptCurrentInBackground)
    }

    // MARK: - Not feeding itself

    @Test("the agent's own writes never become work for the agent")
    func ownWritesAreNotWork() {
        // The index for a large disk lives inside the folder somebody is most
        // likely to have authorised, so saving it arrives back as a change and
        // triggers a save. Shipped without this guard the app rewrote a 273 MB
        // file every few seconds, forever, at 1.6% of a core — and the agent,
        // which nobody is watching, would do it silently.
        let own = "/Users/someone/Library/Application Support/DiskBop"
        #expect(IndexUpkeep.isOwnWrite(own, under: own))
        #expect(IndexUpkeep.isOwnWrite(own + "/Indexes", under: own))
        #expect(IndexUpkeep.isOwnWrite(own + "/Indexes/uuid-abc.idx", under: own))

        let changed = [own + "/Indexes", "/Users/someone/Movies/Footage"]
        #expect(IndexUpkeep.worthRefreshing(changed, own: own) == ["/Users/someone/Movies/Footage"])
        #expect(IndexUpkeep.worthRefreshing([own + "/Indexes"], own: own).isEmpty)
    }

    @Test("a folder that merely starts with the same letters is not ours")
    func siblingFoldersAreNotOurs() {
        // "DiskBop Exports" next to "DiskBop" is somebody's own folder, and
        // dropping their changes would stop tracking it without a word.
        let own = "/Users/someone/Library/Application Support/DiskBop"
        #expect(!IndexUpkeep.isOwnWrite(own + "-old", under: own))
        #expect(!IndexUpkeep.isOwnWrite(own + " Exports", under: own))
    }

    @Test("with no folder of our own, nothing is ours")
    func noOwnFolderMeansNothingIsOurs() {
        #expect(!IndexUpkeep.isOwnWrite("/anywhere", under: nil))
    }

    @Test("our own folder is spelled the way an event spells it")
    func ownPathHasNoTrailingSlash() throws {
        // FSEvents never puts a slash on the end of a directory, and
        // `path(percentEncoded:)` on a URL built with `.isDirectory` does.
        // With the two spellings apart every comparison above misses, and a
        // process nobody is watching refreshes on its own writes for as long
        // as it runs.
        let own = try #require(AppSupport.ownPath)
        #expect(!own.hasSuffix("/"))

        // Spelled through a URL, the way the filesystem and FSEvents spell
        // it, rather than by gluing "/Indexes" onto the string under test.
        // That distinction is the test: a URL normalises the double slash
        // away, so this fails the moment the slash comes back, where
        // `own + "/Indexes"` kept the broken value agreeing with itself.
        let event = URL(filePath: own, directoryHint: .isDirectory)
            .appending(path: "Indexes", directoryHint: .notDirectory)
            .path(percentEncoded: false)
        #expect(IndexUpkeep.isOwnWrite(event, under: own))
        #expect(IndexUpkeep.worthRefreshing([event, "/Volumes/Studio/Footage"], own: own) ==
            ["/Volumes/Studio/Footage"])
    }

    // MARK: - The debounce

    @Test("the debounce grows with the index and stays inside its bounds")
    func debounceScalesWithTheIndex() {
        // Same figures as the app's, because they do the same work: every
        // refresh pays for one pass over the parent column whatever changed,
        // so a bigger disk folds more bursts into one refresh.
        #expect(IndexUpkeep.debounce(forEntries: 0) == .milliseconds(400))
        #expect(IndexUpkeep.debounce(forEntries: 100_000) == .milliseconds(400))
        #expect(IndexUpkeep.debounce(forEntries: 1_000_000) == .milliseconds(625))
        #expect(IndexUpkeep.debounce(forEntries: 10_000_000) == .milliseconds(2000))
    }

    @Test("An expensive scan delays only full retries and has a fixed, bounded deadline")
    func fullScanPacing() {
        var pacing = IndexUpkeep.Pacing()
        let now = ContinuousClock.now
        let count = 5_000_000
        #expect(pacing.delay(entries: count, fullScan: true, now: now) == .seconds(2))
        pacing.finishedScan(entries: count, started: now - .seconds(4), now: now)
        #expect(pacing.delay(entries: count, fullScan: true, now: now) == .seconds(60))
        #expect(pacing.delay(entries: count, fullScan: false, now: now) == .seconds(2))
        for offset in 1...60 {
            let time = now + .seconds(offset)
            #expect(pacing.remaining(fullScan: true, now: time) == .seconds(60 - offset))
        }
        pacing.finishedScan(entries: 2, started: now - .seconds(20), now: now)
        #expect(pacing.remaining(fullScan: true, now: now) == .seconds(60))
        pacing.finishedScan(entries: count, started: now - .seconds(900), now: now)
        #expect(pacing.remaining(fullScan: true, now: now) == .seconds(300))
        pacing.finishedScan(entries: 2, started: now - .milliseconds(50), now: now)
        #expect(pacing.delay(entries: 2, fullScan: true, now: now) == .milliseconds(400))
    }

    @Test("Large indexes coalesce continuous edits but react quickly after a quiet spell")
    func sustainedEdits() {
        var pacing = IndexUpkeep.Pacing()
        let now = ContinuousClock.now
        let count = 5_000_000
        pacing.finishedBatch(entries: count, now: now)
        #expect(pacing.delay(entries: count, fullScan: false, now: now) == .seconds(4))
        #expect(pacing.delay(entries: count, fullScan: false, now: now + .seconds(1)) == .seconds(3))
        #expect(pacing.delay(entries: count, fullScan: false, now: now + .seconds(3)) == .seconds(2))
        #expect(pacing.delay(entries: count, fullScan: false, now: now + .seconds(30)) == .seconds(2))
        #expect(pacing.remaining(fullScan: true, now: now) == .zero)
        pacing.finishedBatch(entries: 2_000, now: now)
        #expect(pacing.delay(entries: 2_000, fullScan: false, now: now) == .milliseconds(400))
    }
}
