//
//  SampleDisks.swift
//  DiskBopKitTests
//
//  Disks and indexes made up in memory, so the screens can be laid out and
//  checked without plugging anything in. Nothing here is a claim about a real
//  Mac: the figures are chosen to exercise the states, not to look plausible.
//

import Foundation
@testable import DiskBopCore
@testable import DiskBopKit

@MainActor
enum SampleDisks {

    static func volume(
        name: String,
        connection: DiscoveredVolume.Connection,
        media: MediaKind,
        encrypted: Bool = false,
        mounted: Bool = true,
        root: Bool = false
    ) -> DiscoveredVolume {
        DiscoveredVolume(
            identity: VolumeIdentity(uuid: name),
            url: mounted ? URL(filePath: "/Volumes/\(name)") : nil,
            name: name,
            connection: connection,
            mediaKind: media,
            format: "APFS",
            isReadOnly: false,
            isEncrypted: encrypted,
            isRoot: root,
            ejectable: mounted && connection == .external
        )
    }

    /// A disk with no volume UUID, which DiskBop identifies weakly and says so.
    static func weakVolume(name: String) -> DiscoveredVolume {
        DiscoveredVolume(
            identity: VolumeIdentity(name: name, created: Date(timeIntervalSince1970: 1_500_000)),
            url: nil,
            name: name,
            connection: .external,
            mediaKind: .rotational,
            format: "exFAT",
            isReadOnly: false,
            isEncrypted: false,
            isRoot: false
        )
    }

    static func disk(
        _ volume: DiscoveredVolume,
        total: Int64,
        available: Int64,
        watching: Bool = true,
        filesAge: TimeInterval? = 120,
        access: Bool = true
    ) -> Disk {
        let disk = Disk(volume: volume, lastSeen: Date().addingTimeInterval(-86_400 * 2))
        if total > 0 {
            disk.capacity = CapacityReading(
                total: total,
                available: available,
                purgeable: nil,
                metric: .available,
                readAt: Date().addingTimeInterval(-4)
            )
        }
        disk.isWatching = watching
        disk.filesUpdatedAt = filesAge.map { Date().addingTimeInterval(-$0) }
        if access, let url = volume.url {
            disk.accessURL = url
        }
        return disk
    }

    /// The four cards on the overview, one per state the screen has to handle.
    static func overview() -> [Disk] {
        [
            disk(
                volume(name: "Macintosh HD", connection: .internalDisk, media: .solidState, root: true),
                total: 256 * 1_000_000_000,
                available: 18_400_000_000
            ),
            disk(
                volume(name: "Studio drive", connection: .external, media: .solidState),
                total: 2_000_000_000_000,
                available: 684_000_000_000,
                filesAge: 480
            ),
            disk(
                volume(
                    name: "Private archive",
                    connection: .external,
                    media: .unknown,
                    encrypted: true,
                    mounted: false
                ),
                total: 0,
                available: 0,
                watching: false,
                filesAge: nil,
                access: false
            ),
            disk(
                volume(
                    name: "Travel backup",
                    connection: .external,
                    media: .rotational,
                    mounted: false
                ),
                total: 1_000_000_000_000,
                available: 312_000_000_000,
                watching: false,
                filesAge: nil,
                access: false
            ),
            disk(
                weakVolume(name: "Blue Lacie"),
                total: 2_000_000_000_000,
                available: 120_000_000_000,
                watching: false,
                filesAge: nil,
                access: false
            ),
        ]
    }

    /// A folder in the sample tree.
    struct Item {
        var name: String
        var bytes: Int64 = 0
        var daysAgo: Int32?
        var flags: Inventory.Flags = []
        var children: [Self] = []

        static func folder(_ name: String, _ children: [Self]) -> Self {
            Self(name: name, flags: [.directory], children: children)
        }

        static func file(_ name: String, _ bytes: Int64, daysAgo: Int32?) -> Self {
            Self(name: name, bytes: bytes, daysAgo: daysAgo)
        }
    }

    /// A tree with the shapes the window has to handle: nested folders worth
    /// digging into, a package that is a leaf, a cloud placeholder, and a file
    /// whose date nobody knows.
    static let tree: [Item] = [
        .folder("Footage", [
            .file("Reel 04 — master.mov", 8_240_000_000, daysAgo: 412),
            .file("Conference recording.mov", 2_600_000_000, daysAgo: 190),
            .folder("Selects", [
                .file("reel-04-sel-01.mov", 1_400_000_000, daysAgo: 300),
                .file("reel-04-sel-02.mov", 980_000_000, daysAgo: 300),
            ]),
            Item(
                name: "Holiday 2019.mov",
                bytes: 380_000_000,
                daysAgo: 2100,
                flags: [.dataless]
            ),
        ]),
        .folder("Lisbon 2019", [
            .file("IMG_2201.HEIC", 4_200_000, daysAgo: 2_600),
            .file("IMG_2202.HEIC", 4_100_000, daysAgo: 2_600),
            .file("IMG_2203.HEIC", 4_300_000, daysAgo: 2_600),
            .file("IMG_2204.HEIC", 3_900_000, daysAgo: 2_599),
            .file("IMG_2205.HEIC", 4_050_000, daysAgo: 2_599),
            .file("IMG_2206.HEIC", 4_400_000, daysAgo: 2_598),
            .file("IMG_2207.HEIC", 4_150_000, daysAgo: 2_598),
            .file("IMG_2208.HEIC", 3_800_000, daysAgo: 2_598),
            .file("Boat trip.mov", 1_800_000_000, daysAgo: 2_598),
            .file("Screenshot 2019-08-05 at 18.02.png", 2_400_000, daysAgo: 2_598),
        ]),
        .folder("Archives", [
            .file("Client archive 2023.zip", 3_100_000_000, daysAgo: 780),
            // What Finder's Duplicate makes: the same bytes under a second
            // name, so removing one frees nothing while the other is there.
            // The Duplicates screen exists to say that out loud.
            .file("Client archive 2023 copy.zip", 3_100_000_000, daysAgo: 780),
            .file("Renders 2022.tar.gz", 420_000_000, daysAgo: 900),
            // The same size as the one in Installers, which is what makes a
            // pair worth reading rather than worth assuming.
            .file("Xcode 15 installer.dmg", 1_240_000_000, daysAgo: 240),
        ]),
        .folder("Installers", [
            .file("Xcode 15 installer.dmg", 1_240_000_000, daysAgo: 610),
        ]),
        Item(
            name: "Photo Library.photoslibrary",
            bytes: 940_000_000,
            daysAgo: 12,
            flags: [.directory, .package]
        ),
        .file("Field recordings.wav", 610_000_000, daysAgo: 95),
        .file("scan-batch-0031.tiff", 220_000_000, daysAgo: nil),
        .file("Notes and contracts.pdf", 18_000_000, daysAgo: 40),
    ]

    static func inventory(
        named name: String = "Studio drive", items: [Item] = tree, root: URL? = nil
    ) -> Inventory {
        let storage = InventoryStorage()
        storage.appendRoot(name: name)

        // Breadth first, because a directory has to be numbered before the
        // things inside it can point at it — the same order a real scan
        // produces.
        var pending: [(node: Int32, items: [Item])] = [(0, items)]
        while !pending.isEmpty {
            let (node, items) = pending.removeFirst()
            var batch = DirectoryBatch(
                node: node,
                insidePackage: false,
                handle: nil,
                nameBytes: [],
                entries: [],
                errorCode: 0
            )
            for item in items {
                let offset = UInt32(batch.nameBytes.count)
                batch.nameBytes.append(contentsOf: item.name.utf8)
                batch.entries.append(entry(item, nameOffset: offset))
            }
            let folders = storage.append(batch)
            // `append` hands back the directories in the order they were given.
            let directories = items.filter { $0.flags.contains(.directory) }
            for (index, child) in folders.enumerated() where index < directories.count {
                pending.append((child, directories[index].children))
            }
        }
        return storage.finish(root: root ?? URL(filePath: "/Volumes/\(name)"), deviceID: 1)
    }

    private static func entry(_ item: Item, nameOffset: UInt32) -> ScannedEntry {
        let now = Int32(Date().timeIntervalSinceReferenceDate)
        let day: Int32 = 86_400
        let modified: Int32 = item.daysAgo.map { now - $0 * day } ?? Inventory.unknownDate
        return ScannedEntry(
            nameOffset: nameOffset,
            nameLength: UInt16(item.name.utf8.count),
            flags: item.flags.rawValue,
            kind: FileKindTable.kind(forName: item.name).rawValue,
            fileID: UInt64(nameOffset) + 12,
            logicalSize: item.bytes,
            allocatedSize: item.flags.contains(.dataless) ? 0 : item.bytes,
            modified: modified
        )
    }

    /// Eight days of history and a week of falling capacity, so the Changes
    /// and Weather screens have something true to draw.
    static func giveHistory(to disk: Disk, inventory: Inventory) {
        let now = Date()

        // A week of readings losing about 55 GiB a day, which is twelve days
        // of room: enough to land in Filling rather than Clear, so the card
        // shows the sentence and what is doing it.
        var log = CapacityLog()
        var moment = now.addingTimeInterval(-8 * 86_400)
        while moment <= now {
            let daysLeft = now.timeIntervalSince(moment) / 86_400
            _ = log.append(CapacityPoint(
                readAt: moment,
                available: 684_000_000_000 + Int64(daysLeft * 55_000_000_000),
                total: 2_000_000_000_000
            ))
            moment = moment.addingTimeInterval(3600)
        }
        disk.capacityLog = log
        disk.weatherTracker = WeatherTracker(
            shown: Weather.forecast(from: log, now: now, isLow: false)
        )

        // Eight days of folders, each a little smaller than the next, so the
        // Changes screen and the recap have real movement to describe rather
        // than eight identical days.
        let today = DirectorySnapshot(of: inventory, takenAt: now)
        disk.memorySnapshots = (1...8).reversed().map { daysAgo in
            let age = Double(daysAgo)
            let folders = today.folders.map { folder -> DirectorySnapshot.Folder in
                let factor: Double
                switch folder.name {
                // Footage has been filling up all week.
                case "Footage": factor = 1 - 0.04 * age
                // Archives was cleared out three days ago.
                case "Archives": factor = daysAgo > 3 ? 1.8 : 1
                default: factor = 1 - 0.005 * age
                }
                return DirectorySnapshot.Folder(
                    fileID: folder.fileID,
                    parentFileID: folder.parentFileID,
                    name: folder.name,
                    allocatedSize: Int64(Double(folder.allocatedSize) * factor),
                    logicalSize: Int64(Double(folder.logicalSize) * factor),
                    descendants: folder.descendants,
                    flags: folder.flags
                )
            }
            return DirectorySnapshot(
                takenAt: now.addingTimeInterval(-age * 86_400),
                rootPath: today.rootPath,
                isPartial: false,
                folders: folders
            )
        }
        disk.lastSnapshotDay = Calendar.current.startOfDay(for: now)
    }

    /// A map of somebody else's disk, as one would arrive.
    static func map(from person: String = "Dad's Mac") -> DiskMap {
        let tree = inventory(named: "Dad's Macintosh HD")
        return DiskMap(
            envelope: DiskMap.Envelope(
                from: person,
                savedAt: Date().addingTimeInterval(-12 * 86_400),
                diskName: "Dad's Macintosh HD",
                total: 256_000_000_000,
                available: 18_400_000_000,
                scopePath: tree.rootPath,
                unreadableCount: 0
            ),
            inventory: tree
        )
    }

    /// A model wired up as the window would find it, with one disk selected.
    static func model(selecting index: Int = 1) -> AppModel {
        let model = AppModel(settings: .temporary())
        let disks = overview()
        let tree = inventory()
        disks[1].inventory = tree
        disks[1].childIndex = ChildIndex(tree)
        // One folder over the allowance somebody gave it, so the card shows
        // that line and the row shows its pill.
        disks[1].allowances = [tree.rootPath + "/Footage": 8_000_000_000]
        giveHistory(to: disks[1], inventory: tree)
        giveMedia(to: disks[1], inventory: tree)
        // Two disks in the drawer, one with a note, one identified weakly.
        disks[3].note = "blue one, top drawer"
        disks[3].inventory = tree
        disks[4].note = "in the camera bag"
        // The twin tables the "also on Blue Lacie" sentence needs. In the app
        // these are built off the main thread when a screen asks; here they
        // are built up front so a rendered screen shows what a real one would.
        for disk in disks {
            guard let inventory = disk.inventory else { continue }
            disk.twins = Twins.Table(
                of: inventory,
                disk: disk.identity,
                diskName: disk.volume.name,
                lastSeen: disk.volume.isMounted ? nil : disk.lastSeen
            )
        }
        model.adopt(disks)
        model.select(.disk(disks[index].identity))
        return model
    }
}

// MARK: - Media

@MainActor
extension SampleDisks {

    /// What Spotlight would have recorded about the sample tree's photos and
    /// videos, so the Reel, its lenses and its events have something to show.
    /// Nothing here is read from a file: these are the values a real Spotlight
    /// index would hand back.
    static func giveMedia(to disk: Disk, inventory: Inventory) {
        var table = MediaTable()
        let iPhone = table.intern("iPhone 12")
        let sony = table.intern("Sony ILCE-7M3")
        let taken = recorded(iPhone: iPhone, sony: sony)
        for node in 1..<inventory.count {
            let name = inventory.name(of: node)
            guard let recorded = taken[name] else { continue }
            var entry = MediaTable.Entry()
            entry.taken = stamp(recorded.when)
            entry.camera = recorded.camera
            entry.duration = recorded.duration
            entry.width = 3_840
            entry.height = 2_160
            entry.modified = inventory.modified[node]
            entry.source = [.spotlight]
            if name.hasPrefix("Conference") {
                entry.lastOpened = stamp("2024-02-03 10:00:00")
            }
            table.set(entry, for: inventory.fileID[node])
        }
        disk.mediaTable = table
    }

    /// What Spotlight would have recorded for one file.
    struct Recorded {
        var when: String
        var camera: Int32
        var duration: Int32
    }

    static func stamp(_ text: String) -> Int32 {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return Int32((formatter.date(from: text) ?? Date()).timeIntervalSinceReferenceDate)
    }

    /// A trip, a burst inside it, a screenshot and one video nobody has a
    /// record of opening.
    private static func recorded(iPhone: Int32, sony: Int32) -> [String: Recorded] {
        var taken: [String: Recorded] = [
            "Reel 04 — master.mov":
                Recorded(when: "2019-08-03 11:20:00", camera: sony, duration: 2_940),
            "Conference recording.mov":
                Recorded(when: "2019-08-04 09:15:00", camera: sony, duration: 5_400),
            "reel-04-sel-01.mov":
                Recorded(when: "2019-08-03 11:41:00", camera: sony, duration: 320),
            "reel-04-sel-02.mov":
                Recorded(when: "2019-08-03 11:41:03", camera: sony, duration: 300),
            "Holiday 2019.mov":
                Recorded(when: "2019-08-05 18:02:00", camera: iPhone, duration: 210),
            "scan-batch-0031.tiff":
                Recorded(when: "2019-08-03 12:00:00", camera: iPhone, duration: 0),
        ]
        // The trip: eight shots over three days, three of them a second apart,
        // which is what a finger on a shutter
        // produces and what the Bursts lens is for.
        let trip = [
            ("IMG_2201.HEIC", "2019-07-03 09:14:00"),
            ("IMG_2202.HEIC", "2019-07-03 11:42:10"),
            ("IMG_2203.HEIC", "2019-07-03 11:42:11"),
            ("IMG_2204.HEIC", "2019-07-03 11:42:13"),
            ("IMG_2205.HEIC", "2019-07-04 10:05:00"),
            ("IMG_2206.HEIC", "2019-07-04 17:31:00"),
            ("IMG_2207.HEIC", "2019-07-05 08:50:00"),
            ("IMG_2208.HEIC", "2019-07-05 19:12:00"),
        ]
        for (name, when) in trip {
            taken[name] = Recorded(when: when, camera: iPhone, duration: 0)
        }
        taken["Boat trip.mov"] = Recorded(when: "2019-07-05 16:20:00", camera: iPhone, duration: 412)
        taken["Screenshot 2019-08-05 at 18.02.png"] = Recorded(
            when: "2019-08-05 18:02:00",
            camera: iPhone,
            duration: 0
        )
        return taken
    }
}
