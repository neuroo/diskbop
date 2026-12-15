//
//  DiskBopApp.swift
//  DiskBop
//

import AppKit
import SwiftUI
import UserNotifications
import DiskBopCore

extension Bundle {
    var shortVersion: String {
        object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }
}

public struct DiskBopApp: App {

    public init() {}

    static let repository = "neuroo/diskbop"

    static let repositoryURL: URL = {
        guard let url = URL(string: "https://github.com/\(repository)") else {
            preconditionFailure("\(repository) is not a usable URL path")
        }
        return url
    }()

    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    public var body: some Scene {
        // First, so macOS opens it at launch: a `MenuBarExtra` ahead of it
        // leaves the app running with nothing on screen.
        Window("DiskBop", id: MainWindowScene.id) {
            MainWindow(model: delegate.model)
        }
        .windowResizability(.contentMinSize)
        // Wide enough for the Space screen to put its columns beside the list
        // of what is big below them. Under this it stacks them, which works
        // and is not what somebody should meet first.
        .defaultSize(width: 1280, height: 820)
        .windowStyle(.hiddenTitleBar)
        .defaultPosition(.center)
        .commands {
            // The only menu DiskBop adds. Everything else about a disk is on
            // the disk's own screen, where the disk it applies to is obvious.
            CommandGroup(replacing: .newItem) {
                Button("Open a Disk Map…") {
                    if let map = DiskMapService.open() { delegate.model.adopt(map) }
                }
                .keyboardShortcut("o")
                Button("Open a List…") { delegate.model.isOpeningList = true }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                    .disabled(delegate.model.selectedDisk?.inventory == nil)
            }
        }

        MenuBarExtra {
            MenuContent(model: delegate.model)
        } label: {
            // Template rendering comes from the asset catalog, so the glyph
            // follows the menu bar's tint in either appearance.
            Image("MenuBarIcon")
                .accessibilityLabel("DiskBop")
        }
        // A window, not a menu: the popover shows several disks with their
        // states, which a list of menu items cannot say clearly.
        .menuBarExtraStyle(.window)

        // Qualified: `Settings` in this module is DiskBop's own settings
        // object, and the unqualified name would find that instead of the
        // scene.
        SwiftUI.Settings {
            SettingsView(model: delegate.model)
        }

        Window("About DiskBop", id: AboutWindowScene.id) {
            AboutView()
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .defaultPosition(.center)
        // Without this, an accessory app's window drags a File/Edit/View menu
        // into existence.
        .commandsRemoved()
    }
}

/// Disks have to be found at launch, not the first time a view happens to
/// appear, so the menu has something to show before the window is opened.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {

    let model = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.start()
        model.restoreMaps()
        // A notice about a disk filling up is only useful if it takes you to
        // the screen that says what filled it.
        UNUserNotificationCenter.current().delegate = self
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(volumesChanged),
            name: NSWorkspace.didMountNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(volumesChanged),
            name: NSWorkspace.didUnmountNotification,
            object: nil
        )
    }

    /// A disk appearing or going away changes what the window should show, and
    /// is also the only moment an external disk's capacity is worth reading
    /// without being asked.
    @objc private func volumesChanged() {
        Task { @MainActor in await model.refreshVolumes(readCapacity: true) }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list])
    }

    /// Open the relevant disk even when only free space is being watched.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        let raw = info[Notices.diskKey] as? String
        Task { @MainActor in
            if let raw {
                model.openChanges(forDiskWithIdentity: VolumeIdentity(rawValue: raw))
            }
            model.showWindow?()
        }
        completionHandler()
    }

    /// Double-clicking a `.diskbop` file opens it here.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            guard url.pathExtension == DiskMapService.fileExtension else { continue }
            guard let map = DiskMapService.load(url) else { continue }
            model.adopt(map)
        }
        model.showWindow?()
    }

    /// Clicking the Dock icon after the window was closed has to bring it
    /// back, which SwiftUI does not do for a `Window` scene on its own.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !hasVisibleWindows else { return true }
        model.showWindow?()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        // The one moment an index is always worth writing: it exists to make
        // the next launch fast, and there may not be another chance. It has to
        // happen before this function returns — see `saveIndexesNow`.
        model.saveIndexesNow()
        model.stop()
    }

    /// Closing the window leaves the menu item running, which is the point of
    /// a menu bar app.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

enum MainWindowScene {
    static let id = "main"

    /// Without the activation the window opens behind whatever the user was
    /// working in.
    @MainActor
    static func show(using openWindow: OpenWindowAction) {
        NSApp.activate()
        openWindow(id: id)
    }
}

enum AboutWindowScene {
    static let id = "about"

    @MainActor
    static func show(using openWindow: OpenWindowAction) {
        NSApp.activate()
        openWindow(id: id)
    }
}
