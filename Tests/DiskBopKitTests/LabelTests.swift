//
//  LabelTests.swift
//  DiskBopKitTests
//
//  The label is the one thing DiskBop makes that is meant to be printed and
//  cut out, so the page size is the test: 89 × 51 mm, whatever anything else
//  does to it.
//

import Foundation
import PDFKit
import Testing
@testable import DiskBopKit

@MainActor
@Suite("A disk label")
struct LabelTests {

    @Test("The page is a business card, in points")
    func pageSize() throws {
        let model = SampleDisks.model()
        let disk = try #require(model.drawerDisks.first)
        let data = try #require(DiskLabel.pdf(for: disk, folders: [
            (name: "Footage", size: 820_000_000_000),
        ]))
        let document = try #require(PDFDocument(data: data))
        #expect(document.pageCount == 1)

        let page = try #require(document.page(at: 0))
        let box = page.bounds(for: .mediaBox)
        // 89 × 51 mm at 72 points to the inch.
        #expect(abs(box.width - 252) < 1)
        #expect(abs(box.height - 144) < 1)
    }

    @Test("It carries the note and the folders, and says when it was made")
    func contents() throws {
        let model = SampleDisks.model()
        let disk = try #require(model.drawerDisks.first { !$0.note.isEmpty })
        let data = try #require(DiskLabel.pdf(for: disk, folders: [
            (name: "Footage", size: 820_000_000_000),
        ]))
        let text = try #require(PDFDocument(data: data)?.string)
        #expect(text.contains(disk.volume.name))
        #expect(text.contains(disk.note))
        #expect(text.contains("Footage"))
        #expect(text.contains("DiskBop"))
    }

    @Test("An encrypted disk's folder names never reach the paper")
    func encryptedKeepsItsNames() throws {
        let model = SampleDisks.model()
        let disk = try #require(model.disks.first { $0.volume.isEncrypted })
        let data = try #require(DiskLabel.pdf(for: disk, folders: [
            (name: "Secrets", size: 1_000),
        ]))
        let text = try #require(PDFDocument(data: data)?.string)
        #expect(!text.contains("Secrets"))
        #expect(text.contains(disk.volume.name))
    }
}

@MainActor
@Suite("A sheet of labels")
struct LabelSheetTests {

    @Test("Ten to a page, at the size a page is")
    func pageSize() throws {
        let model = SampleDisks.model()
        let disks = model.drawerDisks.map { disk in
            (disk: disk, folders: [(name: "Footage", size: Int64(820_000_000_000))])
        }
        let data = try #require(DiskLabel.sheet(for: disks))
        let document = try #require(PDFDocument(data: data))
        #expect(document.pageCount >= 1)

        let page = try #require(document.page(at: 0))
        let box = page.bounds(for: .mediaBox)
        #expect(abs(box.width - DiskLabel.sheetSize.width) < 1)
        #expect(abs(box.height - DiskLabel.sheetSize.height) < 1)
        #expect(DiskLabel.perSheet == 10)
    }

    @Test("An encrypted disk contributes no folder names, even on a sheet")
    func encryptedStaysQuiet() throws {
        let model = SampleDisks.model()
        let disk = try #require(model.disks.first { $0.volume.isEncrypted })
        let data = try #require(DiskLabel.sheet(for: [
            (disk: disk, folders: [(name: "Secrets", size: Int64(1))]),
        ]))
        let document = try #require(PDFDocument(data: data))
        let text = document.string ?? ""
        #expect(!text.contains("Secrets"))
        #expect(text.contains(disk.volume.name))
    }
}
