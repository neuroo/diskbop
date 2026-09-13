//
//  Cautions.swift
//  DiskBopCore
//

import Foundation

/// Something worth knowing about an item before it goes to the Trash.
///
/// **These are facts, not advice.** DiskBop does not tell anybody a file is
/// safe to delete, and the reverse of that rule is not "stay quiet": somebody
/// who reads paths for a living looks at `~/Library/Containers/…` and sees
/// immediately that an app put it there, and looks at a 40 GB folder and knows
/// that ticking it ticks the twelve thousand things inside. Somebody who does
/// not read paths sees two rows the same shape. Saying the difference out loud
/// is the whole of this file.
public struct Caution: Sendable, Equatable, Identifiable {

    /// How much of somebody's attention this is worth. A `note` is a fact
    /// about what the thing is; a `warning` is a fact about what would be lost
    /// that the row itself does not show.
    public enum Weight: Sendable, Equatable {
        case note
        case warning
    }

    public let text: String
    public let weight: Weight

    public var id: String { text }

    public init(_ text: String, _ weight: Weight = .note) {
        self.text = text
        self.weight = weight
    }
}

public enum Cautions {

    /// What to say about one item, most important first.
    ///
    /// Deliberately short. Four lines of warning on every row is a wall
    /// somebody scrolls past, which protects nobody — so each rule below earns
    /// its place by being something the row does not already show.
    public static func about(_ node: Int, in inventory: Inventory) -> [Caution] {
        guard node >= 0, node < inventory.count else { return [] }
        let flags = inventory.flags(of: node)
        var cautions: [Caution] = []

        if let what = whatItIs(node, flags: flags, in: inventory) { cautions.append(what) }
        if let carried = whatGoesWithIt(node, flags: flags, in: inventory) {
            cautions.append(carried)
        }
        if let place = whereItLives(inventory.path(of: node)) { cautions.append(place) }
        if flags.contains(.dataless) {
            // Its size is real and its storage is not, so the number beside it
            // is not space that comes back.
            cautions.append(Caution(
                "This one is only in iCloud, so moving it frees nothing on this Mac."
            ))
        }
        if flags.contains(.incompleteSubtree) {
            cautions.append(Caution(
                "Part of this could not be read, so it may hold more than it says.",
                .warning
            ))
        }
        return cautions
    }

    /// An app is not a file, whatever the list looks like.
    private static func whatItIs(
        _ node: Int,
        flags: Inventory.Flags,
        in inventory: Inventory
    ) -> Caution? {
        guard flags.contains(.package) else { return nil }
        let name = inventory.name(of: node)
        let suffix = (name as NSString).pathExtension.lowercased()
        switch suffix {
        case "app":
            return Caution("An app. Moving it to the Trash is how a Mac uninstalls one.", .warning)
        case "photoslibrary", "aplibrary", "tvlibrary", "musiclibrary":
            return Caution(
                "A library, with everything in it. Open the app that made it before "
                    + "moving this, and check there is another copy.",
                .warning
            )
        default:
            return Caution("macOS shows this as one item, and everything inside goes with it.")
        }
    }

    /// A folder's row shows a size. What it does not show is that the size is
    /// other things — and those are what somebody would actually miss.
    private static func whatGoesWithIt(
        _ node: Int,
        flags: Inventory.Flags,
        in inventory: Inventory
    ) -> Caution? {
        guard flags.contains(.directory), !flags.contains(.package) else { return nil }
        let inside = Int(inventory.descendants[node])
        guard inside > 0 else { return Caution("An empty folder.") }
        return Caution("Everything inside goes too — \(Count.items(inside)).", .warning)
    }

    /// Where a thing lives says who put it there.
    ///
    /// Only the places somebody could plausibly reach while clearing space,
    /// and only where the answer changes what they would do. A folder deep in
    /// somebody's own documents gets nothing said about it, because there is
    /// nothing to say that they do not already know better than this app does.
    static func whereItLives(_ path: String) -> Caution? {
        let parts = path.split(separator: "/").map(String.init)
        guard !parts.isEmpty else { return nil }

        // The system's own. Under the sandbox these are unreachable anyway,
        // but an index can be made of a disk that is not the one booted from.
        if let first = parts.first, ["System", "usr", "bin", "sbin", "private", "etc"].contains(first) {
            return Caution(
                "Part of macOS itself. Moving this can stop the Mac working.",
                .warning
            )
        }
        if parts.first == "Applications" || parts.contains("Applications") {
            return Caution("This is where apps are installed.", .warning)
        }
        if parts.contains("Library") {
            return Caution(
                "Inside a Library folder, which is where apps keep what they need to "
                    + "run. An app may lose its settings or its data.",
                .warning
            )
        }
        return nil
    }
}
