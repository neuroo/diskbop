//
//  TrashServiceTests.swift
//  DiskBopKitTests
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore
@testable import DiskBopKit

@MainActor
@Suite("Trash", .serialized)
struct TrashServiceTests {

    private func items(_ inventory: Inventory, names: [String]) -> [ReviewSelection.Item] {
        let selection = ReviewSelection()
        for name in names {
            guard let node = (1..<inventory.count).first(where: { inventory.name(of: $0) == name })
            else { continue }
            selection.toggle(node: Int32(node), in: inventory)
        }
        return selection.chosen
    }

    private func emptyFromTrash(_ outcome: TrashOutcome) {
        // Leaving test files in a real person's Trash would be rude.
        guard let trash = try? FileManager.default.url(
            for: .trashDirectory, in: .userDomainMask, appropriateFor: nil, create: false
        ) else { return }
        for path in outcome.moved {
            let name = URL(filePath: path).lastPathComponent
            try? FileManager.default.removeItem(at: trash.appending(path: name))
        }
    }

    @Test("chosen files go to the Trash and are reported")
    func movesToTrash() async throws {
        var fixture = try FixtureTree(name: "trash")
        defer { fixture.remove() }
        try fixture.file("diskbop-test-one.bin", bytes: 4096)
        try fixture.file("diskbop-test-two.bin", bytes: 8192)
        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory

        let chosen = items(inventory, names: ["diskbop-test-one.bin", "diskbop-test-two.bin"])
        let outcome = await TrashService.move(chosen)
        defer { emptyFromTrash(outcome) }

        #expect(outcome.moved.count == 2)
        #expect(outcome.failures.isEmpty)
        #expect(outcome.isCompleteSuccess)
        #expect(outcome.headline == "2 items moved to Trash")
        for item in chosen {
            #expect(!FileManager.default.fileExists(atPath: item.path))
        }
    }

    @Test("a file that changed since it was chosen is refused, and said so")
    func changedFileIsRefused() async throws {
        var fixture = try FixtureTree(name: "trash-changed")
        defer { fixture.remove() }
        try fixture.file("diskbop-test-changed.bin", bytes: 4096)
        try fixture.file("diskbop-test-intact.bin", bytes: 4096)
        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let chosen = items(
            inventory, names: ["diskbop-test-changed.bin", "diskbop-test-intact.bin"]
        )

        // Someone kept working while the review screen was open.
        try fixture.file("diskbop-test-changed.bin", bytes: 900_000)

        let outcome = await TrashService.move(chosen)
        defer { emptyFromTrash(outcome) }

        #expect(outcome.moved.count == 1)
        #expect(outcome.failures.count == 1)
        #expect(outcome.failures.first?.name == "diskbop-test-changed.bin")
        #expect(outcome.headline == "1 moved. 1 couldn't be moved.")
        // The one that changed is still there, untouched.
        #expect(FileManager.default.fileExists(
            atPath: fixture.root.appending(path: "diskbop-test-changed.bin").path
        ))
    }

    @Test("a file that is already gone is reported rather than failing the batch")
    func missingFileIsReported() async throws {
        var fixture = try FixtureTree(name: "trash-missing")
        defer { fixture.remove() }
        try fixture.file("diskbop-test-vanished.bin", bytes: 1024)
        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let chosen = items(inventory, names: ["diskbop-test-vanished.bin"])
        try FileManager.default.removeItem(
            at: fixture.root.appending(path: "diskbop-test-vanished.bin")
        )

        let outcome = await TrashService.move(chosen)
        #expect(outcome.moved.isEmpty)
        #expect(outcome.failures.first?.reason == "It's no longer there.")
    }

    @Test("a different file at the same path is not what was chosen")
    func replacedFileIsRefused() async throws {
        var fixture = try FixtureTree(name: "trash-replaced")
        defer { fixture.remove() }
        let path = "diskbop-test-replaced.bin"
        try fixture.file(path, bytes: 2048)
        let inventory = try DirectoryScanner.scan(root: fixture.root).get().inventory
        let chosen = items(inventory, names: [path])

        // Same name, same size, different file.
        try FileManager.default.removeItem(at: fixture.root.appending(path: path))
        try fixture.file(path, bytes: 2048)

        let outcome = await TrashService.move(chosen)
        defer { emptyFromTrash(outcome) }
        #expect(outcome.moved.isEmpty)
        #expect(outcome.failures.first?.reason == "A different file is at this location now.")
    }
}
