//
//  ThumbnailRequest.swift
//  DiskBopKit
//

import DiskBopCore
import SwiftUI

extension Thumbnails.Key {
    /// A disconnected disk or imported map can contain paths that happen to
    /// exist on this Mac. They are never a source of local previews.
    @MainActor
    static func local(_ node: Int, in inventory: Inventory, on disk: Disk, size: Int) -> Self? {
        guard disk.volume.isMounted, !disk.isMap, disk.accessURL != nil,
              inventory.fileID.indices.contains(node),
              disk.inventory?.revision == inventory.revision,
              !inventory.flags(of: node).contains(.dataless) else { return nil }
        return Self(
            path: inventory.path(of: node),
            size: size,
            fileID: inventory.fileID[node],
            modified: inventory.modified[node],
            logical: inventory.logicalSize[node]
        )
    }
}

/// Keep only the image binding in the callback. Capturing a media cell would
/// also hold the full inventory it was built from until Quick Look finished.
struct ThumbnailRequest: ViewModifier {
    let source: Thumbnails
    let key: Thumbnails.Key?
    @Binding var image: NSImage?
    @State private var subscription: Thumbnails.Subscription?

    func body(content: Content) -> some View {
        content
            .onAppear { request() }
            .onChange(of: key) { _, _ in request() }
            .onDisappear { reset() }
    }

    private func request() {
        reset()
        guard let key else { return }
        subscription = source.request(key, isCloudOnly: false) { [output = $image] result in
            output.wrappedValue = result
        }
    }

    private func reset() {
        source.cancel(subscription)
        subscription = nil
        image = nil
    }
}
