//
//  AppLeftovers.swift
//  DiskBopCore
//

import Foundation

/// What an app leaves behind in a Library folder when it is dragged to the
/// Trash.
///
/// Moving an app to the Trash moves the bundle. Its preferences, its caches,
/// its saved state, its containers and whatever it wrote into Application
/// Support stay where they are, and on a Mac that has had a few hundred apps
/// through it that is real space and a genuinely tedious thing to find by
/// hand. This is the one job every Mac cleaner is bought for that DiskBop
/// could not do.
///
/// **Matched on the bundle identifier, not the name.** A folder called
/// `Photos` in Application Support belongs to whoever wrote it, and guessing
/// from an app called Photos is how an uninstaller takes somebody's library.
/// The identifier is what the app itself declared; the two places a name is
/// used are the ones macOS names by app rather than by identifier, and both
/// require an exact match.
///
/// Nothing here deletes. It answers "what is there", the review sheet is what
/// moves it, and it goes to the Trash like everything else.
public enum AppLeftovers {

    /// One thing an app left behind.
    public struct Item: Sendable, Equatable, Identifiable {
        public enum Kind: String, Sendable, Equatable {
            case preferences
            case caches
            case savedState
            case container
            case groupContainer
            case applicationSupport
            case logs
            case launchAgent
            case webStorage

            /// What to call it on screen.
            public var label: String {
                switch self {
                case .preferences: "Preferences"
                case .caches: "Caches"
                case .savedState: "Saved windows"
                case .container: "Container"
                case .groupContainer: "Shared container"
                case .applicationSupport: "Application Support"
                case .logs: "Logs"
                case .launchAgent: "Launch agent"
                case .webStorage: "Web storage"
                }
            }

            /// Whether what is in here is the app's own housekeeping or
            /// something the person made.
            ///
            /// Caches and saved window positions are the app's business.
            /// Application Support and a container are where apps keep
            /// documents, libraries and licences, and an uninstaller that
            /// treats those as rubbish is how somebody loses their work.
            public var mayHoldPersonalData: Bool {
                switch self {
                case .applicationSupport, .container, .groupContainer: true
                case .preferences, .caches, .savedState, .logs, .launchAgent, .webStorage: false
                }
            }
        }

        public let path: String
        public let kind: Kind
        public let allocated: Int64
        public let isDirectory: Bool

        public var id: String { path }

        public init(path: String, kind: Kind, allocated: Int64, isDirectory: Bool) {
            self.path = path
            self.kind = kind
            self.allocated = allocated
            self.isDirectory = isDirectory
        }

        public var name: String { (path as NSString).lastPathComponent }
    }

    /// Everything one app left in `library`, with what each of them takes up.
    ///
    /// - Parameter bundleID: the identifier the app declared. Without one
    ///   there is nothing safe to match on and the answer is nothing.
    public static func of(
        bundleID: String,
        named name: String? = nil,
        in library: URL,
        using manager: FileManager = .default
    ) -> [Item] {
        guard !bundleID.isEmpty, bundleID.contains(".") else { return [] }

        var found: [Item] = []
        func consider(_ relative: String, _ kind: Item.Kind) {
            let url = library.appending(path: relative, directoryHint: .notDirectory)
            guard let item = describe(url, kind: kind, using: manager) else { return }
            found.append(item)
        }

        consider("Preferences/\(bundleID).plist", .preferences)
        consider("Caches/\(bundleID)", .caches)
        consider("Saved Application State/\(bundleID).savedState", .savedState)
        consider("Containers/\(bundleID)", .container)
        consider("Application Support/\(bundleID)", .applicationSupport)
        consider("Logs/\(bundleID)", .logs)
        consider("LaunchAgents/\(bundleID).plist", .launchAgent)
        consider("HTTPStorages/\(bundleID)", .webStorage)
        consider("WebKit/\(bundleID)", .webStorage)

        // The two macOS names by app rather than by identifier. Exact match
        // only: a folder that merely starts with the name belongs to somebody
        // else until proven otherwise.
        if let name, !name.isEmpty {
            consider("Application Support/\(name)", .applicationSupport)
            consider("Logs/\(name)", .logs)
        }

        // Group containers carry a team prefix, so the identifier is a suffix
        // rather than the whole name. Matched on the whole trailing
        // identifier, never on a fragment of it.
        found.append(contentsOf: groupContainers(for: bundleID, in: library, using: manager))
        return found.sorted { $0.allocated > $1.allocated }
    }

    private static func groupContainers(
        for bundleID: String,
        in library: URL,
        using manager: FileManager
    ) -> [Item] {
        let folder = library.appending(path: "Group Containers", directoryHint: .isDirectory)
        guard let names = try? manager.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
        else { return [] }
        return names.compactMap { entry in
            guard entry == bundleID || entry.hasSuffix(".\(bundleID)") else { return nil }
            let url = folder.appending(path: entry, directoryHint: .isDirectory)
            return describe(url, kind: .groupContainer, using: manager)
        }
    }

    /// What is at this path, or nothing if there is nothing there.
    private static func describe(
        _ url: URL,
        kind: Item.Kind,
        using manager: FileManager
    ) -> Item? {
        let path = url.path(percentEncoded: false)
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: path, isDirectory: &isDirectory) else { return nil }
        return Item(
            path: path,
            kind: kind,
            allocated: size(of: url, isDirectory: isDirectory.boolValue, using: manager),
            isDirectory: isDirectory.boolValue
        )
    }

    /// Allocated bytes, which is the number that comes back — the same one the
    /// index reports everywhere else in this app.
    private static func size(
        of url: URL,
        isDirectory: Bool,
        using manager: FileManager
    ) -> Int64 {
        guard isDirectory else { return allocated(of: url) }
        guard let walk = manager.enumerator(
            at: url,
            includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey],
            options: [.skipsPackageDescendants]
        ) else { return 0 }
        var total: Int64 = 0
        for case let child as URL in walk {
            total += allocated(of: child)
        }
        return total
    }

    private static func allocated(of url: URL) -> Int64 {
        let values = try? url.resourceValues(
            forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey]
        )
        guard values?.isRegularFile == true else { return 0 }
        return Int64(values?.totalFileAllocatedSize ?? 0)
    }
}
