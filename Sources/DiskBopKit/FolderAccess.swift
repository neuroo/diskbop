//
//  FolderAccess.swift
//  DiskBop
//

import AppKit
import Foundation

/// Permission to read a folder, and the bookmark that brings it back after a
/// relaunch.
///
/// A disk being visible is not permission to read it. The user picking a folder
/// in the system's own panel is what grants access, and a security-scoped
/// bookmark is what makes that grant survive a restart — there is no way to
/// ask for it silently, and an app that appears to have done so has simply not
/// been sandboxed yet.
@MainActor
final class FolderAccess {

    /// An open grant. Access is started when the grant is made and stopped
    /// when it is given up: leaving scopes open indefinitely leaks kernel
    /// resources, and never opening them makes every read fail.
    final class Grant {
        let url: URL
        private var isOpen: Bool

        init?(url: URL) {
            self.url = url
            self.isOpen = url.startAccessingSecurityScopedResource()
            // A folder the process can already read — anything outside the
            // sandbox, or the app's own container — reports false here and is
            // still perfectly readable, so this is not a failure.
        }

        func release() {
            guard isOpen else { return }
            url.stopAccessingSecurityScopedResource()
            isOpen = false
        }

        deinit {
            if isOpen { url.stopAccessingSecurityScopedResource() }
        }
    }

    /// The sealed system volume and the Data volume make up one startup
    /// disk in Finder. A home-directory grant normally resolves to Data.
    nonisolated static func belongs(_ folder: URL, to volume: DiscoveredVolume) -> Bool {
        guard let mount = volume.url, folder.isFileURL,
              let values = try? folder.resourceValues(forKeys: [.volumeURLKey, .isDirectoryKey]),
              values.isDirectory == true, let root = values.volume else { return false }
        let path = root.standardizedFileURL.path
        if volume.isRoot && (path == "/" || path == "/System/Volumes/Data") { return true }
        return path == mount.standardizedFileURL.path
    }

    /// Whether a folder can already be read without asking for anything.
    ///
    /// Inside the sandbox this is false for everything the person has not
    /// chosen, so the panel still opens exactly when it has to. Outside it — a
    /// direct-download build, or one that has been given Full Disk Access —
    /// most of a disk is readable already, and a panel asking permission that
    /// is not needed teaches people to click Allow without reading it.
    static func isReadable(_ url: URL) -> Bool {
        let path = url.path(percentEncoded: false)
        let descriptor = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        // Opening a directory succeeds in places listing it does not, so the
        // question is asked the way the scanner asks it.
        var buffer = [UInt8](repeating: 0, count: 4096)
        var attributes = attrlist()
        attributes.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME)
        let read = buffer.withUnsafeMutableBytes { bytes in
            getattrlistbulk(descriptor, &attributes, bytes.baseAddress, bytes.count, 0)
        }
        return read >= 0
    }

    /// Asks for a folder with the system panel. `nil` when the user cancels,
    /// which is an ordinary outcome and not an error to report.
    static func request(
        startingAt suggestion: URL?, message: String, prompt: String = "Scan folder", showHidden: Bool = false
    ) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.message = message
        panel.prompt = prompt
        panel.showsHiddenFiles = showHidden
        if let suggestion { panel.directoryURL = suggestion }
        NSApp.activate()
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func bookmark(for url: URL) -> Data? {
        if let scope = try? url.bookmarkData(options: .withSecurityScope) { return scope }
        // Unrestricted local builds have no security scope to encode.
        return try? url.bookmarkData(options: .minimalBookmark)
    }

    /// Reopens a remembered folder. A stale bookmark is refreshed where the
    /// system allows it; one that cannot be resolved at all means the folder
    /// has to be chosen again, which the window says rather than failing
    /// silently at the next scan.
    static func resolve(_ data: Data) -> (url: URL, refreshed: Data?)? {
        for options: URL.BookmarkResolutionOptions in [
            [.withSecurityScope, .withoutUI, .withoutMounting], [.withoutUI, .withoutMounting],
        ] {
            var isStale = false
            if let url = try? URL(
                resolvingBookmarkData: data,
                options: options,
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                return (url, isStale ? bookmark(for: url) : nil)
            }
        }
        return nil
    }
}
