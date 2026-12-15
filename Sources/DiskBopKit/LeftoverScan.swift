//
//  LeftoverScan.swift
//  DiskBop
//

import Foundation
import DiskBopCore

/// Finding what an app left in Library, off the thread that draws.
enum LeftoverScan {

    /// One app, as the index has it plus the one thing the index cannot know.
    struct App: Sendable, Equatable, Identifiable {
        var id: String { path }
        let name: String
        let path: String
        /// What the app declared itself to be.
        let bundleID: String
        /// The app's own name without `.app`, for the two places macOS names
        /// a folder after the app rather than after its identifier.
        var shortName: String {
            name.hasSuffix(".app") ? String(name.dropLast(4)) : name
        }
    }

    /// The app at a path, or nothing if it will not say what it is.
    ///
    /// **This reads a file's contents**, which is a thing DiskBop otherwise
    /// does in three documented places and nowhere else. The three lines that
    /// justify it: it is `Info.plist` inside the bundle, which is the app's
    /// own manifest rather than anybody's data; there is no other way to learn
    /// an identifier, and matching leftovers on a *name* is how an
    /// uninstaller takes somebody's photo library; and it happens only when
    /// somebody has asked this question about this app, never during a scan.
    static func app(at path: String, named name: String) -> App? {
        guard name.hasSuffix(".app") else { return nil }
        guard let bundle = Bundle(url: URL(filePath: path)),
              let identifier = bundle.bundleIdentifier, !identifier.isEmpty else { return nil }
        return App(name: name, path: path, bundleID: identifier)
    }

    /// What it left behind, measured. Off the main thread: sizing a container
    /// walks it.
    static func find(_ app: App) async -> [AppLeftovers.Item] {
        let library = URL(filePath: NSHomeDirectory())
            .appending(path: "Library", directoryHint: .isDirectory)
        return await ScanThread.run("leftovers", quality: .userInitiated) {
            AppLeftovers.of(bundleID: app.bundleID, named: app.shortName, in: library)
        }
    }

    /// Leftovers as review items.
    ///
    /// `node` is `-1`: these did not come from the index and have no node
    /// number, and borrowing one would be borrowing something else's.
    static func items(_ leftovers: [AppLeftovers.Item]) -> [ReviewSelection.Item] {
        leftovers.compactMap { item in
            let url = URL(filePath: item.path)
            var info = stat()
            guard lstat(url.path, &info) == 0 else { return nil }
            let modified = Inventory.referenceSeconds(fromUnix: Int64(info.st_mtimespec.tv_sec))
            return ReviewSelection.Item(
                node: -1,
                path: item.path,
                name: item.name,
                allocated: item.allocated,
                logical: item.isDirectory ? item.allocated : info.st_size,
                fileID: info.st_ino,
                modified: modified,
                isPackage: false,
                isDirectory: item.isDirectory,
                deviceID: info.st_dev
            )
        }
    }
}
