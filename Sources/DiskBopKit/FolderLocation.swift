//
//  FolderLocation.swift
//  DiskBop
//

import DiskBopCore
import Foundation

/// A rescan can give the same folder a new node number or give its old
/// number to a different folder. Only reuse the display for the same path,
/// access grant and visibility settings. Actions still require a matching revision.
struct FolderLocation: Equatable {
    let access: UUID
    let path: String
    let hidden: Bool
    let minimum: Int64

    @MainActor
    init(_ model: AppModel, disk: Disk, minimum: Int64 = 0) {
        access = disk.scopeID
        let scope = Int(model.query.scope)
        if let index = disk.inventory, scope >= 0, scope < index.count {
            path = index.path(of: scope)
        } else {
            path = ""
        }
        hidden = model.settings.showsHiddenFiles
        self.minimum = minimum
    }
}
