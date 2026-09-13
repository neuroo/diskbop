//
//  TrashRequestTests.swift
//  DiskBopKitTests
//
//  Asking for something to go to the Trash, and what has to be true before it
//  does. Nothing here moves a file without a confirmation the person gave for
//  the disk they are actually looking at.
//

import Foundation
import Testing
import DiskBopFixtures
@testable import DiskBopCore
@testable import DiskBopKit

@Suite("Asking to Trash")
struct TrashRequestTests {

    init() { ModelFixtures.useScratchHome() }

    @MainActor
    private func mountedDisk(at root: URL, name: String = "Audit") -> Disk {
        ModelFixtures.mountedDisk(at: root, name: name)
    }

    @MainActor
    private func showing(_ disk: Disk, in model: AppModel) {
        ModelFixtures.showing(disk, in: model)
    }

    /// A question about one disk's files has no answer on another's. Asking,
    /// switching disks and then confirming used to move the right files and
    /// book the removal against the wrong index — two disks wrong from one
    /// click, and nothing on screen to say so.
    @MainActor
    @Test("a confirmation does not survive changing disks")
    func trashConfirmationBelongsToItsDisk() async throws {
        var fixture = try FixtureTree(name: "model-trash-switch")
        defer { fixture.remove() }
        try fixture.file("doomed.bin", bytes: 900_000)

        let model = AppModel(settings: .temporary())
        let disk = mountedDisk(at: fixture.root, name: "Audit trash switch")
        let other = mountedDisk(at: fixture.root, name: "Audit trash elsewhere")
        model.disks = [disk, other]
        model.route = .disk(disk.identity)
        await model.scan(disk)
        model.settings.confirmsBeforeTrash = true

        let inventory = try #require(disk.inventory)
        let node = try #require(
            (1..<inventory.count).first { inventory.name(of: $0) == "doomed.bin" }
        )
        model.requestTrash([Int32(node)])
        #expect(model.pendingTrash.count == 1)

        // Somebody clicks the other disk while the question is on screen.
        model.select(.disk(other.identity))
        #expect(model.pendingTrash.isEmpty)

        // And confirming now does nothing at all — the file is still there.
        model.confirmPendingTrash()
        try await Task.sleep(for: .milliseconds(50))
        #expect(FileManager.default.fileExists(atPath: fixture.root.appending(path: "doomed.bin").path))
    }
}
