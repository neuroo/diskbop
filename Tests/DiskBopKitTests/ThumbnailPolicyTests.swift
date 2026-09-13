//
//  ThumbnailPolicyTests.swift
//  DiskBopKitTests
//
//  The rules around previews are the reason the privacy promise survives
//  having pictures in the app, so they are the thing worth testing: never for
//  a file that lives only in iCloud, never more than the cache holds, and
//  cancelled when a cell scrolls away.
//

import Testing
@testable import DiskBopKit

@MainActor
@Suite("Thumbnail policy")
struct ThumbnailPolicyTests {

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
