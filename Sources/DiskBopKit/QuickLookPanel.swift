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

    /// Opens the panel on one file, or closes it if it is already showing it.
    func toggle(_ path: String) {
        guard FileManager.default.fileExists(atPath: path) else { return }
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible, url?.path(percentEncoded: false) == path {
            panel.orderOut(nil)
            return
        }
        url = URL(filePath: path)
        panel.dataSource = self
        panel.delegate = self
        panel.makeKeyAndOrderFront(nil)
        panel.reloadData()
    }

    func close() {
        guard let panel = QLPreviewPanel.shared(), panel.isVisible else { return }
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
