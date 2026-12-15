//
//  StorageBoundary.swift
//  DiskBopCore
//

/// Old copies in the Trash and system-maintained indexes don't represent
/// a working installation. They're still counted in the general disk view.
public enum StorageBoundary {
    static let excluded: Set<String> = [
        ".Trash", ".Trashes", ".Spotlight-V100", ".DocumentRevisions-V100", ".fseventsd",
    ]

    static func isExcluded(_ path: String) -> Bool {
        path.split(separator: "/").contains { excluded.contains(String($0)) }
    }

    public static func isInTrash(_ path: String) -> Bool {
        path.split(separator: "/").contains { $0 == ".Trash" || $0 == ".Trashes" }
    }
}
