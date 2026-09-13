//
//  AgentService.swift
//  DiskBop
//

import Foundation
import ServiceManagement

/// Registering the background agent with launchd.
///
/// `SMAppService.agent(plistName:)` and nothing else: the plist ships inside
/// the app at `Contents/Library/LaunchAgents/`, so there is no privileged
/// helper to install, nothing written to `~/Library/LaunchAgents`, and
/// unregistering takes the whole thing away again. macOS lists it under Login
/// Items as a background item the owner can switch off themselves.
@MainActor
enum AgentService {

    /// The launchd label, which is also what the plist beside it is called —
    /// launchd requires the two to match, so they are derived rather than
    /// written out twice.
    static let label = "com.neuroo.diskbop.agent"
    static let plistName = "\(label).plist"

    enum Failure: LocalizedError {
        /// Switched off in System Settings, which the app cannot override.
        case blockedBySystemSettings
        /// No bundle, so no plist to register — a build run straight from
        /// SwiftPM, which is a normal thing for a developer to be doing.
        case notBundled
        case system(any Error)

        var errorDescription: String? {
            switch self {
            case .blockedBySystemSettings:
                "macOS is blocking this. Turn DiskBop on under Login Items."
            case .notBundled:
                "Background indexing needs the built app, not a command-line build."
            case .system(let error):
                error.localizedDescription
            }
        }
    }

    private static var service: SMAppService { .agent(plistName: plistName) }

    /// Whether the agent is registered with launchd. Not whether it is
    /// *running* — a registered agent with nothing to watch has stopped on
    /// purpose, and `AgentBridge` is what answers the running question.
    static var isRegistered: Bool {
        isBundled && service.status == .enabled
    }

    /// A plist only exists inside a built bundle. Asking ServiceManagement to
    /// register one that is not there throws, which is a confusing thing to
    /// show somebody who is simply running `swift run`.
    static var isBundled: Bool {
        Bundle.main.url(
            forResource: label, withExtension: "plist", subdirectory: "Library/LaunchAgents"
        ) != nil
    }

    static func setEnabled(_ enabled: Bool) throws {
        guard isBundled else { throw Failure.notBundled }
        let service = service
        do {
            if enabled {
                guard service.status != .enabled else { return }
                try service.register()
            } else {
                guard service.status == .enabled else { return }
                try service.unregister()
            }
        } catch {
            throw Failure.system(error)
        }

        // register() reports success even when System Settings has the app
        // switched off; only the status afterwards tells the truth. Without
        // this the switch sits on while nothing is ever indexed.
        if enabled, service.status == .requiresApproval {
            throw Failure.blockedBySystemSettings
        }
    }

    static func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
