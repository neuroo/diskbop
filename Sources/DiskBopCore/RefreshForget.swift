//
//  RefreshForget.swift
//  DiskBopCore
//

extension InventoryRefresh {

    /// Takes items out of the index that are known to have left the disk,
    /// without reading anything.
    ///
    /// For what DiskBop moved to the Trash itself. Everything else waits for a
    /// re-read of the folder it was in, and rightly — a change noticed from
    /// outside is only a hint about which directory to look at again. This is
    /// not a hint: the app moved these, one at a time, checking each one's
    /// identity immediately before it did.
    ///
    /// It exists because a refresh cannot run while a full scan is in flight —
    /// racing it would throw one of the two answers away — and a scan of a
    /// three-million-entry disk runs for minutes. Everything somebody trashed
    /// in that window stayed on screen as though nothing had happened.
    ///
    /// It calls the same `remove(subtreeAt:)` the refresh does, so a folder's
    /// total comes down by exactly what left, a hard link's storage is handed
    /// to a surviving name, and nothing here can drift from the path that a
    /// rescan is checked against. Removing something already removed does
    /// nothing, so the refresh that follows is free to notice it again.
    public static func forget(
        paths: [String],
        in inventory: inout Inventory,
        children: inout ChildIndex?,
        options: ScanOptions = ScanOptions(),
        matching expectedIDs: [String: UInt64] = [:]
    ) -> Int {
        guard !inventory.isEmpty, !paths.isEmpty else { return 0 }
        let existing = children.flatMap { $0.accounts(for: inventory) ? $0 : nil }
        let context = Context(
            inventory: inventory, children: existing, options: options, token: ScanToken()
        )
        defer { context.reader.release() }

        context.logsChanges = false
        var gone = 0
        let resolved = context.children.resolve(paths: paths, in: inventory)
        for path in paths {
            guard let node = resolved[path], node > 0, !inventory.flags(of: Int(node)).contains(.removed)
            else { continue }
            if let expected = expectedIDs[path], inventory.fileID[Int(node)] != expected { continue }
            gone += remove(subtreeAt: Int(node), in: &inventory, context: context)
        }
        context.finish(in: &inventory)
        children = context.children.wantsRebuild ? nil : context.children
        if gone > 0 { inventory.revision = .random(in: 1...UInt64.max) }
        return gone
    }
}
