//
//  QuickLookPanel.swift
//  DiskBop
//

import AppKit
import QuickLookUI

/// The system Quick Look panel, the one the space bar opens in Finder.
///
/// macOS generates the preview and owns the window; DiskBop hands it a URL and
/// nothing else. Like every other preview in the app, it is asked for only
/// because somebody pressed a key, and nothing about it is written down.
@MainActor
final class QuickLookPanel: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {

    static let shared = QuickLookPanel()

    private var url: URL?
    /// Separating eligibility from presentation keeps automated checks from
    /// opening a system panel or downloading a cloud-only file.
    static func previewURL(_ path: String, isCloudOnly: Bool) -> URL? {
        guard !isCloudOnly, FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(filePath: path)
    }

    /// Opens the panel on one file, or closes it if it is already showing it.
    ///
    /// Never for a file that lives only in iCloud. Quick Look would
    /// download it to make the preview, which on a metered connection or a
    /// nearly-full disk is real harm done by the app whose job is to free
    /// space. `Thumbnails.request` has had this guard all along and this did
    /// not, so ⌘Y was a way around it — the caller is made to say, rather than
    /// trusted to remember, for the same reason.
    func toggle(_ path: String, isCloudOnly: Bool) {
        guard let preview = Self.previewURL(path, isCloudOnly: isCloudOnly),
              let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible, url?.path(percentEncoded: false) == path {
            panel.orderOut(nil)
            return
        }
        url = preview
        panel.dataSource = self
        panel.delegate = self
        panel.makeKeyAndOrderFront(nil)
        panel.reloadData()
    }

    func close() {
        guard url != nil, let panel = QLPreviewPanel.shared(), panel.isVisible else { return }
        panel.orderOut(nil)
    }

    // The signatures are the framework's, implicitly unwrapped optionals and
    // all; they cannot be spelled any other way.
    // swiftlint:disable implicitly_unwrapped_optional
    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { url == nil ? 0 : 1 }
    }

    nonisolated func previewPanel(
        _ panel: QLPreviewPanel!,
        previewItemAt index: Int
    ) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated { url as NSURL? }
    }
    // swiftlint:enable implicitly_unwrapped_optional
}
