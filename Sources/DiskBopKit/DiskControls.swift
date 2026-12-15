//
//  DiskControls.swift
//  DiskBop
//
//  The furniture around a disk's file list: its two switches and its menu, the
//  banner that says what is true about the disk right now, and the picker for
//  its three screens.
//

import SwiftUI
import DiskBopCore

/// Everything a disk's screen can put in front of you, in one place.
///
/// They are gathered here because they belong to the screen rather than to any
/// one row, and because a view that both lists files and presents six sheets
/// is a view nobody can read.
struct DiskSheets: ViewModifier {

    let model: AppModel
    let disk: Disk
    @Binding var isReviewing: Bool
    @Binding var allowanceFor: String?

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isReviewing) {
                ReviewSheet(model: model, disk: disk)
            }
            .sheet(isPresented: Binding(get: { model.sift.isOffloading },
                                        set: { model.sift.isOffloading = $0 })) {
                OffloadSheet(model: model, disk: disk)
            }
            .sheet(item: Binding(get: { allowanceFor.map(AllowancePath.init) },
                                 set: { allowanceFor = $0?.path })) { item in
                AllowanceSheet(model: model, disk: disk, path: item.path)
            }
            .sheet(isPresented: Binding(get: { model.isShowingAllowances },
                                        set: { model.isShowingAllowances = $0 })) {
                AllowanceListSheet(model: model, disk: disk)
            }
            .sheet(isPresented: Binding(get: { model.isShowingYear },
                                        set: { model.isShowingYear = $0 })) {
                YearSheet(model: model, disk: disk)
            }
            .sheet(isPresented: Binding(get: { model.isOpeningList },
                                        set: { model.isOpeningList = $0 })) {
                FlaggedListSheet(model: model, disk: disk)
            }
            .confirmationDialog(
                trashPrompt,
                isPresented: Binding(
                    get: { !model.pendingTrash.isEmpty },
                    set: { if !$0 { model.cancelPendingTrash() } }
                ),
                titleVisibility: .visible
            ) {
                Button("Move to Trash", role: .destructive) { model.confirmPendingTrash() }
                Button("Cancel", role: .cancel) { model.cancelPendingTrash() }
            } message: {
                Text(trashDetail)
            }
    }

    private var trashPrompt: String {
        let items = model.pendingTrash
        guard items.count != 1 else { return "Move “\(items[0].name)” to the Trash?" }
        return "Move \(items.count) items to the Trash?"
    }

    private var trashDetail: String {
        let items = model.pendingTrash
        let total = items.reduce(0) { $0 + $1.allocated }
        var detail: [String] = []
        if items.count == 1, let item = items.first { detail.append(item.path) }
        if items.contains(where: \.isDirectory) {
            detail.append("This moves the entire folder and everything inside it, including hidden files.")
        }
        if model.tab == .tools {
            detail.append("Quit the tool first. It may need this data for sessions, settings or projects.")
        }
        if items.contains(where: \.isCloudOnly) {
            detail.append("Changes to cloud files can sync to other devices.")
        }
        detail.append("\(ByteText.short(total)) on disk. Space is freed only after you empty the Trash.")
        return detail.joined(separator: "\n\n")
    }
}

/// Watching and file updates are separate switches, because they are separate
/// costs: one is a capacity reading, the other is a walk of the tree.
struct DiskControls: View {
    let model: AppModel
    let disk: Disk
    @State private var isSavingMap = false

    var body: some View {
        HStack(spacing: 8) {
            if !disk.isMap, disk.volume.isMounted, !disk.volume.isTemporaryImage {
                Toggle("Watch", isOn: Binding(
                    get: { disk.isWatching },
                    set: { model.setWatching($0, for: disk) }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
                .fixedSize()
                .help("Keep space readings up to date and watch the folders you allow.")
                Divider().frame(height: 16).padding(.horizontal, 4)
            }
            if disk.isMap {
                Button("Forget this map") { model.forget(disk) }
                    .buttonStyle(.bopQuiet)
            } else if disk.state.isBusy {
                Button("Stop") { disk.scanToken?.cancel() }
                    .buttonStyle(.bopQuiet)
            } else if disk.inventory != nil, disk.volume.isMounted {
                Button("Rescan") { Task { await model.scan(disk) } }
                    .buttonStyle(.bopSoft)
                    // A disk that is not here cannot be re-read, and a button
                    // that quietly does nothing is worse than a disabled one.
                    .disabled(disk.accessURL == nil || !disk.volume.isMounted)
            }
            EjectButton(model: model, disk: disk)
            Menu {
                if !disk.volume.isMounted, !disk.isMap {
                    Toggle("Watch when connected", isOn: Binding(
                        get: { disk.isWatching },
                        set: { model.setWatching($0, for: disk) }
                    ))
                }
                if !disk.volume.isTemporaryImage {
                    Toggle("Pause file updates", isOn: Binding(
                        get: { disk.arePausedFileUpdates },
                        set: { model.setFileUpdatesPaused($0, for: disk) }
                    ))
                    Divider()
                }
                Button("Check space now") { Task { await model.refreshCapacity(of: disk) } }
                if disk.volume.isMounted, !disk.isMap {
                    Button("Explore whole disk…") { model.requestAccess(for: disk, wholeDisk: true) }
                    Button("Choose a different folder…") {
                        model.requestAccess(for: disk, wholeDisk: false)
                    }
                }
                if let url = disk.accessURL {
                    Button("Show checked folder in Finder") { TrashService.reveal(url.path) }
                }
                if !disk.volume.isTemporaryImage {
                    Divider()
                    Button("Allowances…") { model.isShowingAllowances = true }
                    Button("Show this year so far") { model.isShowingYear = true }
                }
                Divider()
                if disk.volume.isEncrypted {
                    // Rule 6: the file names on an encrypted disk never leave
                    // it, and a map is nothing but file names.
                    Text("DiskBop doesn't save disk maps of encrypted disks, "
                        + "so their file names never leave the disk.")
                } else {
                    Button("Save a disk map…") { isSavingMap = true }
                        .disabled(disk.inventory == nil)
                }
                Button("Open a list…") { model.isOpeningList = true }
                    .disabled(disk.inventory == nil)
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Palette.cardEdge, lineWidth: 1)
            }
        }
        .sheet(isPresented: $isSavingMap) {
            SaveMapSheet(model: model, disk: disk)
        }
    }
}

/// A line of context above the results. Amber, never red: a disconnected disk
/// is a fact about the afternoon, not an error anyone needs to fix.
struct Banner: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(Palette.warning)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.warning.opacity(0.10))
    }
}

/// Keep the common views visible and leave every view reachable by shortcut.
struct TabPicker: View {
    let model: AppModel
    /// A disk map has no history, so it has no Changes screen to offer.
    var tabs: [AppModel.DiskTab] = AppModel.DiskTab.allCases

    var body: some View {
        HStack(spacing: 2) {
            ForEach(tabs.filter { primary.contains($0) }, id: \.self) { tab in
                Button {
                    model.tab = tab
                } label: {
                    Text(tab.label)
                        .font(.system(size: 12, weight: model.tab == tab ? .semibold : .regular))
                        .foregroundStyle(model.tab == tab ? Palette.accent : Palette.inkSoft)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(model.tab == tab ? Palette.accentSoft : .clear)
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(shortcut(for: tab), modifiers: .command)
            }
            let other = tabs.filter { !primary.contains($0) }
            if !other.isEmpty {
                Menu(primary.contains(model.tab) ? "More" : model.tab.label) {
                    ForEach(other, id: \.self) { tab in
                        Button(tab.label) { model.tab = tab }
                            .keyboardShortcut(shortcut(for: tab), modifiers: .command)
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .padding(.horizontal, 8)
            }
        }
        .padding(2)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Palette.cardEdge, lineWidth: 1)
        }
        .fixedSize()
    }

    private let primary: [AppModel.DiskTab] = [.space, .map, .files]

    private func shortcut(for tab: AppModel.DiskTab) -> KeyEquivalent {
        switch tab {
        case .space: "1"
        case .map: "2"
        case .files: "3"
        case .changes: "4"
        case .strata: "5"
        case .media: "6"
        case .duplicates: "7"
        case .tools: "8"
        }
    }
}
