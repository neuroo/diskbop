//
//  DiskMapService.swift
//  DiskBop
//

import AppKit
import DiskBopCore

/// Saving and opening disk maps.
///
/// Two files travel by whatever means the two people already use — mail,
/// AirDrop, a memory stick. The app still links no networking library, which
/// is the point: the "help my dad with his disk" case is served without
/// DiskBop ever making a connection.
@MainActor
enum DiskMapService {

    static let fileExtension = "diskbop"

    /// Where opened maps are copied to, so the original can be deleted.
    static func mapsDirectory() -> URL? {
        guard let base = AppSupport.directory() else { return nil }
        let folder = base.appending(path: "Maps", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// The sheet's wording matters more than the mechanism: a map is a list of
    /// someone's file names, and they should know that before it leaves.
    static let warning = """
        A disk map lists the names, sizes and dates of every file DiskBop checked on this disk, \
        so someone can look through it on their own Mac. It contains no file contents and nothing \
        that identifies your Mac. Share it only with someone you trust with those names.
        """

    static func save(_ disk: Disk, from label: String) {
        guard let inventory = disk.inventory else { return }
        guard !disk.volume.isEncrypted else { return }

        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(disk.volume.name) disk map.\(fileExtension)"
        panel.message = warning
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let map = DiskMap(
            envelope: DiskMap.Envelope(
                from: label,
                savedAt: Date(),
                diskName: disk.volume.name,
                total: disk.capacity?.total ?? 0,
                available: disk.capacity?.available ?? 0,
                scopePath: disk.accessURL?.path(percentEncoded: false) ?? inventory.rootPath,
                unreadableCount: inventory.unreadable.count
            ),
            inventory: inventory
        )
        guard let data = try? map.encoded() else { return }
        try? data.write(to: url)
    }

    /// Opens one, copying it in so the original can go.
    static func open() -> DiskMap? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose a disk map someone sent you."
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return load(url)
    }

    static func load(_ url: URL) -> DiskMap? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), let map = try? DiskMap(decoding: data) else {
            return nil
        }
        if let folder = mapsDirectory() {
            try? data.write(to: folder.appending(path: "\(UUID().uuidString).\(fileExtension)"))
        }
        return map
    }

    /// Everything opened before, so maps survive a relaunch.
    static func saved() -> [DiskMap] {
        guard let folder = mapsDirectory(),
              let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else {
            return []
        }
        return names.compactMap { name in
            guard name.hasSuffix(fileExtension) else { return nil }
            guard let data = try? Data(contentsOf: folder.appending(path: name)) else { return nil }
            return try? DiskMap(decoding: data)
        }
    }

    /// Writes back a list of what someone flagged. Nothing is moved by it, and
    /// the file says so in its first line.
    static func saveFlagged(_ items: [ReviewSelection.Item], mapName: String, from: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(mapName) list.txt"
        panel.allowedContentTypes = [.plainText]
        panel.message = "A list of what to look at. Nothing is moved by this file."
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let text = FlaggedList.text(
            items: items.map { (path: $0.path, size: $0.allocated) },
            mapName: mapName,
            from: from
        )
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }
}
