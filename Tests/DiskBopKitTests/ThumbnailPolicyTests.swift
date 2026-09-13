//
//  ThumbnailPolicyTests.swift
//  DiskBopKitTests
//
//  The rules around previews are the reason the privacy promise survives
//  having pictures in the app, so they are the thing worth testing: never for
//  a file that lives only in iCloud, never more than the cache holds, and
//  cancelled when a cell scrolls away.
//

import Foundation
import Testing
@testable import DiskBopKit

@MainActor
@Suite("Thumbnail policy")
struct ThumbnailPolicyTests {

    /// The same rule, on the other way of asking for a preview.
    ///
    /// `Thumbnails` has had this guard since it was written and the Quick Look
    /// panel did not, so ⌘Y on a photo that lives only in iCloud handed the
    /// path to Quick Look — which downloads it to make the preview. The app
    /// whose job is to free space would have filled the disk to show a
    /// picture.
    @Test("⌘Y on a file only in iCloud opens nothing")
    func quickLookNeverForCloudOnly() {
        // A real file, because the panel also refuses one that is not there —
        // and a made-up path would make this pass whether the iCloud guard
        // existed or not. It did: the first version of this test was green
        // against the bug it was written for.
        let real = FileManager.default.temporaryDirectory
            .appending(path: "diskbop-quicklook-\(UUID().uuidString).txt")
        try? Data("hello".utf8).write(to: real)
        defer { try? FileManager.default.removeItem(at: real) }
        let path = real.path(percentEncoded: false)

        let panel = QuickLookPanel()
        panel.toggle(path, isCloudOnly: true)
        #expect(panel.openCount == 0)

        // And the same file, not in the cloud, is opened — a guard that
        // refused everything would pass the line above and be useless.
        panel.toggle(path, isCloudOnly: false)
        #expect(panel.openCount == 1)
        panel.close()
    }

    @Test("A file only in iCloud is never asked about")
    func neverForCloudOnly() {
        let thumbnails = Thumbnails()
        thumbnails.request(path: "/nowhere/ghost.heic", size: 160, isCloudOnly: true) {}
        #expect(thumbnails.requestCount == 0)

        // And an ordinary one is.
        thumbnails.request(path: "/nowhere/here.heic", size: 160, isCloudOnly: false) {}
        #expect(thumbnails.requestCount == 1)
    }

    @Test("The same cell is asked about once")
    func askedOnce() {
        let thumbnails = Thumbnails()
        for _ in 0..<5 {
            thumbnails.request(path: "/nowhere/a.heic", size: 160, isCloudOnly: false) {}
        }
        #expect(thumbnails.requestCount == 1)
    }

    @Test("On a hard disk they go one at a time")
    func serialOnSpinningDisks() {
        let thumbnails = Thumbnails()
        thumbnails.setSerial(true)
        for index in 0..<10 {
            thumbnails.request(path: "/nowhere/\(index).heic", size: 160, isCloudOnly: false) {}
        }
        // One issued, the rest queued behind it.
        #expect(thumbnails.requestCount == 1)
    }

    @Test("Scrolling away cancels what was asked for")
    func cancelling() {
        let thumbnails = Thumbnails()
        thumbnails.setSerial(true)
        thumbnails.request(path: "/nowhere/a.heic", size: 160, isCloudOnly: false) {}
        thumbnails.request(path: "/nowhere/b.heic", size: 160, isCloudOnly: false) {}
        thumbnails.cancel(path: "/nowhere/a.heic", size: 160)
        thumbnails.cancel(path: "/nowhere/b.heic", size: 160)

        // Asking again is a fresh request, which is the point of cancelling.
        thumbnails.request(path: "/nowhere/a.heic", size: 160, isCloudOnly: false) {}
        #expect(thumbnails.requestCount == 2)
    }

    @Test("The cache has a ceiling, in images and in bytes")
    func theCeiling() {
        #expect(Thumbnails.maximumImages == 2_000)
        #expect(Thumbnails.maximumBytes == 200 * 1_048_576)
    }
}
