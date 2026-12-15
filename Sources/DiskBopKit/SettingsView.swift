//
//  SettingsView.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

/// Five tabs, and every switch changes something the app actually does.
///
/// A settings window is where an app's honesty is easiest to check: a control
/// that does nothing, or a default chosen for the developer rather than the
/// owner, shows up here first. Each note says what the setting costs, not just
/// what it does.
struct SettingsView: View {

    let model: AppModel
    @Bindable private var settings: Settings
    @State private var selectedPane = Pane.general

    private enum Pane: String, CaseIterable {
        case general = "General"
        case browsing = "Browsing"
        case scanning = "Scanning"
        case history = "History"
        case storage = "Storage"
    }

    init(model: AppModel) {
        self.model = model
        self.settings = model.settings
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Settings", selection: $selectedPane) {
                ForEach(Pane.allCases, id: \.self) { pane in
                    Text(pane.rawValue).tag(pane)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .padding(.horizontal, 22)
            .padding(.top, 16)
            switch selectedPane {
            case .general: pane { general }
            case .browsing: pane { browsing }
            case .scanning: pane { scanning }
            case .history: pane { history }
            case .storage: StorageSettings(model: model)
            }
        }
        .frame(width: 520, height: 430)
        .background { WindowBackground() }
        .onChange(of: settings.minimumVisibleBytes) { model.runQuery() }
        .onChange(of: settings.showsHiddenFiles) { model.runQuery() }
        .onChange(of: settings.maximumEntries) { model.saveRecords() }
        .onChange(of: settings.capacityInterval) { model.scheduleCapacityChecks() }
        .onChange(of: settings.keepsIndexesForDisconnectedDisks) {
            model.applyDisconnectedStoragePreference()
        }
    }

    private func pane(@ViewBuilder content: () -> some View) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                content()
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background { WindowBackground() }
    }

    // MARK: - General

    @ViewBuilder
    private var general: some View {
        section("Moving things to the Trash") {
            row("Confirm the Trash keyboard shortcut") {
                Toggle("", isOn: $settings.confirmsBeforeTrash).toggleStyle(.switch).labelsHidden()
            }
            note(settings.confirmsBeforeTrash
                ? "Check the selected item before the shortcut moves it to the Trash."
                : "The shortcut moves files to the Trash immediately. Folders and the Move to Trash "
                    + "menu action always ask for confirmation.")
        }
        section("Starting up") {
            LaunchAtLoginToggle()
            note("DiskBop keeps watching the disks you chose while it is running.")
            Divider().overlay(Palette.cardEdge)
            BackgroundIndexingToggle(model: model)
        }
    }

    // MARK: - Browsing

    @ViewBuilder
    private var browsing: some View {
        section("What to show") {
            row("Hide items smaller than") {
                Picker("", selection: $settings.minimumVisibleBytes) {
                    ForEach(Settings.sizeFloors, id: \.self) { floor in
                        Text(floor == 0 ? "Show everything" : ByteText.short(floor)).tag(floor)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            note("A disk holds thousands of small files nobody is looking for. "
                + "Whatever is left out is counted at the bottom of the list.")
            Divider().overlay(Palette.cardEdge)
            row("Show hidden files") {
                Toggle("", isOn: $settings.showsHiddenFiles).toggleStyle(.switch).labelsHidden()
            }
        }
        section("Order") {
            row("Sort new lists by") {
                Picker("", selection: $settings.defaultSort) {
                    ForEach(FileQuery.Sort.allCases, id: \.self) { sort in
                        Text(sort.label).tag(sort)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
        }
    }

    // MARK: - Scanning

    @ViewBuilder
    private var scanning: some View {
        section("How hard to work the disk") {
            Picker("", selection: $settings.scanIntensity) {
                ForEach(ScanOptions.Intensity.allCases, id: \.self) { intensity in
                    Text(intensity.label).tag(intensity)
                }
            }
            .labelsHidden()
            .pickerStyle(.radioGroup)
            note("Automatic scans several folders at once on an SSD. On a spinning hard drive, "
                + "DiskBop reads one folder at a time to reduce head movement, even at full speed.")
        }
        section("Limits") {
            row("Stop after") {
                Picker("", selection: $settings.maximumEntries) {
                    ForEach(Settings.entryLimits, id: \.self) { limit in
                        Text("\(limit.formatted()) items").tag(limit)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            note("A larger limit uses more memory. DiskBop marks results as partial if the scan stops here. "
                + "Rescan to apply the new limit to an existing index.")
        }
        section("Free space") {
            row("Check free space every") {
                Picker("", selection: $settings.capacityInterval) {
                    ForEach(Settings.capacityIntervals, id: \.self) { interval in
                        Text(Self.intervalLabel(interval)).tag(interval)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            note("Watched internal disks only. An external disk is never woken to redraw a "
                + "number nobody is looking at.")
        }
    }

    private static func intervalLabel(_ interval: TimeInterval) -> String {
        let minutes = Int(interval / 60)
        return minutes >= 60 ? "hour" : "\(minutes) minutes"
    }

    // MARK: - History

    @ViewBuilder
    private var history: some View {
        section("Remembering") {
            row("Keep a history of watched disks") {
                Toggle("", isOn: $settings.keepsHistory).toggleStyle(.switch).labelsHidden()
            }
            note("How much each folder held, day by day, so DiskBop can say what grew. "
                + "Turning this off stops writing and deletes nothing. Never kept for an "
                + "encrypted disk.")
            Divider().overlay(Palette.cardEdge)
            row("Keep file lists for disks that are unplugged") {
                Toggle("", isOn: $settings.keepsIndexesForDisconnectedDisks)
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
            note("What lets a disk in the drawer still be searched. See Storage for what it "
                + "costs.")
        }
        section("Notifications") {
            noticeSwitch("Less than 10% free", isOn: $settings.notifiesWhenLow)
            note("Works from the first check, even when you only watch free space.")
            Divider().overlay(Palette.cardEdge)
            noticeSwitch("Filling fast or over a folder limit", isOn: $settings.notifiesWhenFillingFast)
            note("Disk warnings are limited to one per watched disk per day. "
                + "External disks are checked when connected or opened.")
        }
    }

    private func noticeSwitch(_ label: String, isOn: Binding<Bool>) -> some View {
        row(label) {
            Toggle(label, isOn: isOn).toggleStyle(.switch).labelsHidden()
        }
        .onChange(of: isOn.wrappedValue) { _, wanted in
            guard wanted else { return }
            Task {
                if await !Notices.requestPermission() {
                    isOn.wrappedValue = false
                } else if isOn.wrappedValue {
                    await model.refreshCapacities(includingExternal: false)
                }
            }
        }
    }

    // MARK: - Pieces

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.inkFaint)
                .textCase(.uppercase)
                .padding(.leading, 2)
            VStack(alignment: .leading, spacing: 10) {
                content()
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { CardBackground(radius: 12) }
        }
    }

    /// Label left, control right, on every row: a settings pane where the
    /// controls do not line up looks like three panes stacked.
    private func row(_ title: String, @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(Palette.ink)
            Spacer(minLength: 0)
            control()
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(Palette.inkFaint)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Launch at login, asked for rather than assumed.
///
/// `register()` reports success even when System Settings has the app switched
/// off, so only the status afterwards tells the truth — without checking it the
/// switch sits on while nothing happens at login.
struct LaunchAtLoginToggle: View {
    /// Read when the view appears, not while it is being built: asking
    /// ServiceManagement for the app's status from a property initialiser runs
    /// before there is an app to ask about, and the switch renders as nothing
    /// at all.
    @State private var isEnabled = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Text("Start DiskBop at login")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.ink)
                Spacer(minLength: 0)
                Toggle("", isOn: $isEnabled).toggleStyle(.switch).labelsHidden()
            }
            .onChange(of: isEnabled) { _, wanted in
                do {
                    try LoginItem.setEnabled(wanted)
                    failure = nil
                } catch {
                    failure = error.localizedDescription
                    isEnabled = LoginItem.isEnabled
                }
            }
            if let failure {
                Button(failure) { LoginItem.openSystemSettings() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.warning)
                    .multilineTextAlignment(.leading)
            }
        }
        .onAppear { isEnabled = LoginItem.isEnabled }
    }
}

/// Keeping indexes current while the app is closed, asked for rather than
/// assumed.
///
/// Off by default because it is a second process that runs when DiskBop does
/// not, and the note says exactly that. macOS lists it under Login Items as a
/// background item, where it can be switched off without coming back here.
struct BackgroundIndexingToggle: View {

    let model: AppModel
    @State private var isEnabled = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Text("Keep indexing while DiskBop is closed")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.ink)
                Spacer(minLength: 0)
                Toggle("", isOn: $isEnabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .disabled(!AgentService.isBundled)
            }
            .onChange(of: isEnabled) { _, wanted in
                do {
                    try model.setBackgroundIndexing(wanted)
                    failure = nil
                } catch {
                    failure = error.localizedDescription
                    isEnabled = AgentService.isRegistered
                }
            }
            Text("A small background helper keeps the file lists for the disks you watch up to "
                + "date, so the window opens on a current one. It reads names, sizes and dates, "
                + "the same as DiskBop itself, and stops on its own when there is nothing to "
                + "watch. With this off, nothing of DiskBop's runs while it is closed.")
                .font(.system(size: 11))
                .foregroundStyle(Palette.inkFaint)
                .fixedSize(horizontal: false, vertical: true)
            if let failure {
                Button(failure) { AgentService.openSystemSettings() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.warning)
                    .multilineTextAlignment(.leading)
            }
        }
        // Read when the view appears rather than while it is being built:
        // asking ServiceManagement from a property initialiser runs before
        // there is an app to ask about.
        .onAppear { isEnabled = AgentService.isRegistered }
    }
}
