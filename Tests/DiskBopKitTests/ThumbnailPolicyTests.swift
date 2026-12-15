//
//  ThumbnailPolicyTests.swift
//  DiskBopKitTests
//
//  The rules around previews are the reason the privacy promise survives
//  having pictures in the app, so they are the thing worth testing: never for
//  a file that lives only in iCloud, never more than the cache holds, and
//  cancelled when a cell scrolls away.
//

import CoreGraphics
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
    func quickLookNeverForCloudOnly() throws {
        // A real file, because the panel also refuses one that is not there —
        // and a made-up path would make this pass whether the iCloud guard
        // existed or not. It did: the first version of this test was green
        // against the bug it was written for.
        let real = FileManager.default.temporaryDirectory
            .appending(path: "diskbop-quicklook-\(UUID().uuidString).txt")
        try Data("hello".utf8).write(to: real)
        defer { try? FileManager.default.removeItem(at: real) }
        let path = real.path(percentEncoded: false)

        #expect(QuickLookPanel.previewURL(path, isCloudOnly: true) == nil)
        #expect(QuickLookPanel.previewURL(path, isCloudOnly: false)?.path(percentEncoded: false) == path)
        #expect(QuickLookPanel.previewURL(path + ".missing", isCloudOnly: false) == nil)
    }

    private func key(_ name: String, size: Int = 160, modified: Int32 = 0) -> Thumbnails.Key {
        .init(path: "/nowhere/\(name).heic", size: size, fileID: 1, modified: modified, logical: 512)
    }

    private func pixels(side: Int = 8) throws -> CGImage {
        let context = CGContext(
            data: nil,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4 + 64,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        return try #require(context?.makeImage())
    }

    @Test("Cloud-only, disconnected and inaccessible files never request a preview")
    func neverForCloudOnly() throws {
        let model = SampleDisks.model()
        let disk = try #require(model.selectedDisk)
        let index = try #require(disk.inventory)
        let cloud = try #require((1..<index.count).first { index.flags(of: $0).contains(.dataless) })
        #expect(Thumbnails.Key.local(cloud, in: index, on: disk, size: 160) == nil)
        let local = try #require((1..<index.count).first { !index.isDirectory($0) && $0 != cloud })
        #expect(Thumbnails.Key.local(local, in: index, on: disk, size: 160) != nil)
        let original = disk.volume
        disk.volume = SampleDisks.weakVolume(name: "Offline")
        #expect(Thumbnails.Key.local(local, in: index, on: disk, size: 160) == nil)
        disk.volume = original
        disk.accessURL = nil
        #expect(Thumbnails.Key.local(local, in: index, on: disk, size: 160) == nil)
        let thumbnails = Thumbnails()
        thumbnails.request(key("ghost"), isCloudOnly: true) { _ in Issue.record("Unexpected preview") }
        #expect(thumbnails.requestCount == 0)
    }

    @Test("Cells share one request and cancel independently")
    func askedOnce() throws {
        var complete: Thumbnails.Completion?
        let thumbnails = Thumbnails { _, done in
            complete = done
            return {}
        }
        var deliveries = 0
        let first = thumbnails.request(key("a"), isCloudOnly: false) { _ in deliveries += 10 }
        thumbnails.request(key("a"), isCloudOnly: false) { _ in deliveries += 1 }
        thumbnails.cancel(first)
        #expect(thumbnails.requestCount == 1)
        complete?(try pixels())
        #expect(deliveries == 1)
        thumbnails.request(key("a"), isCloudOnly: false) { _ in deliveries += 1 }
        #expect(deliveries == 2)
        thumbnails.request(key("a", modified: 8), isCloudOnly: false) { _ in }
        #expect(thumbnails.requestCount == 2)
        thumbnails.clear()
    }

    @Test("Hard disks load one at a time and every queued cell gets the right image")
    func serialOnSpinningDisks() throws {
        var issued: [Thumbnails.Key] = []
        var callbacks: [Thumbnails.Completion] = []
        let thumbnails = Thumbnails { key, done in
            issued.append(key)
            callbacks.append(done)
            return {}
        }
        thumbnails.setSerial(true)
        var received: [String] = []
        thumbnails.request(key("first"), isCloudOnly: false) { _ in received.append("first") }
        let tiny = key("second", size: 28)
        thumbnails.request(tiny, isCloudOnly: false) { _ in received.append("second") }
        let extra = thumbnails.request(key("skip"), isCloudOnly: false) { _ in received.append("skip") }
        thumbnails.cancel(extra)
        #expect(issued == [key("first")])
        callbacks.first?(try pixels())
        #expect(issued == [key("first"), tiny])
        callbacks.last?(try pixels())
        #expect(received == ["first", "second"])
        #expect(issued.count == 2)
    }

    @Test("Scrolling cancels Quick Look, starts the next cell and ignores a late completion")
    func cancelling() throws {
        var callbacks: [Thumbnails.Completion] = []
        var cancelled = 0
        var displayed: [String] = []
        let thumbnails = Thumbnails { _, done in
            callbacks.append(done)
            return { cancelled += 1 }
        }
        thumbnails.setSerial(true)
        let first = thumbnails.request(key("a"), isCloudOnly: false) { _ in displayed.append("old") }
        thumbnails.request(key("b"), isCloudOnly: false) { _ in displayed.append("b") }
        thumbnails.cancel(first)
        #expect(cancelled == 1)
        try #require(callbacks.count == 2)
        thumbnails.request(key("a"), isCloudOnly: false) { _ in displayed.append("new") }
        callbacks[1](try pixels())
        try #require(callbacks.count == 3)
        callbacks[0](try pixels())
        #expect(displayed == ["b"])
        callbacks[2](try pixels())
        #expect(displayed == ["b", "new"])
    }

    @Test("Fast scrolling starts only four requests and clearing releases them all")
    func fastScroll() throws {
        var callbacks: [Thumbnails.Completion] = []
        var cancelled = 0
        let thumbnails = Thumbnails { _, done in
            callbacks.append(done)
            return { cancelled += 1 }
        }
        for item in 0..<100 {
            thumbnails.request(key("\(item)"), isCloudOnly: false) { _ in Issue.record("Stale image") }
        }
        #expect(callbacks.count == 4)
        thumbnails.clear()
        #expect(cancelled == 4)
        for callback in callbacks { callback(try pixels()) }
        #expect(callbacks.count == 4)
        #expect(thumbnails.bytes == 0)
    }

    @Test("The cache charges decoded pixel rows including padding and evicts by both limits")
    func theCeiling() throws {
        let small = try pixels()
        let large = try pixels(side: 1_024)
        let thumbnails = Thumbnails { key, done in
            done(key.size == 28 ? small : large)
            return {}
        }
        for item in 0...Thumbnails.maximumImages {
            thumbnails.request(key("\(item)", size: 28), isCloudOnly: false) { _ in }
        }
        #expect(thumbnails.bytes == small.bytesPerRow * small.height * Thumbnails.maximumImages)
        for item in 0..<18 {
            thumbnails.request(key("\(item)"), isCloudOnly: false) { _ in }
        }
        let cost = large.bytesPerRow * large.height
        #expect(thumbnails.bytes == (48 * 1_048_576 / cost) * cost)
        #expect(thumbnails.bytes <= Thumbnails.maximumBytes)
        #expect(Thumbnails.maximumImages == 384)
        thumbnails.clear()
        #expect(thumbnails.bytes == 0)
    }
}
