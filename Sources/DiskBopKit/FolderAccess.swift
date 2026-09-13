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

    /// Asks for a folder with the system panel. `nil` when the user cancels,
    /// which is an ordinary outcome and not an error to report.
    static func request(startingAt suggestion: URL?, message: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.message = message
        panel.prompt = "Allow"
        if let suggestion { panel.directoryURL = suggestion }
        NSApp.activate()
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func bookmark(for url: URL) -> Data? {
        try? url.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }

    /// Reopens a remembered folder. A stale bookmark is refreshed where the
    /// system allows it; one that cannot be resolved at all means the folder
    /// has to be chosen again, which the window says rather than failing
    /// silently at the next scan.
    static func resolve(_ data: Data) -> (url: URL, refreshed: Data?)? {
        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: data,
            options: .withSecurityScope,
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else { return nil }
        return (url, isStale ? bookmark(for: url) : nil)
    }
}
