//
//  ToolFoldersView.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

/// Labels only. The system panel picks a path inside the existing grant.
/// Nothing outside that inventory is scanned or saved.
struct ToolFoldersView: View {
    let model: AppModel
    let disk: Disk

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var message = ""
    @State private var checking = false

    private var label: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Custom tool folders").font(.display(18))
            Text("Using a different folder for a tool or its models? Give it a name and choose its "
                 + "data folder inside this scan. Custom folders are for viewing only.")
                .fixedSize(horizontal: false, vertical: true)
            Text(disk.inventory?.rootPath ?? "No scan available")
                .lineLimit(1).truncationMode(.middle).textSelection(.enabled).foregroundStyle(Palette.inkSoft)
            HStack(spacing: 10) {
                TextField("Tool name, such as Codex", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { if canChoose { choose() } }
                Button("Choose folder…") { choose() }.buttonStyle(.bopSoft).disabled(!canChoose)
            }
            if !message.isEmpty {
                Text(message).font(.system(size: 12)).foregroundStyle(Palette.warning)
            }
            Divider()
            if disk.toolFolders.isEmpty {
                Text("No custom folders yet.").foregroundStyle(Palette.inkSoft)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(disk.toolFolders.keys.sorted(), id: \.self) { path in
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(disk.toolFolders[path] ?? "").font(.display(13))
                                    Text(path).font(.system(size: 12)).foregroundStyle(Palette.inkSoft)
                                        .lineLimit(1).truncationMode(.middle).help(path)
                                }
                                Spacer()
                                Button("Remove label") {
                                    disk.toolFolders.removeValue(forKey: path)
                                    model.saveRecords()
                                    message = ""
                                }
                                .buttonStyle(.link)
                                .help("Removes the label and leaves the files in place")
                            }
                            Divider()
                        }
                    }
                }
            }
            HStack {
                if disk.volume.isEncrypted {
                    Text("Labels last until this encrypted disk is closed.")
                        .font(.caption).foregroundStyle(Palette.inkSoft)
                }
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(.bopFilled).keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 540, height: 408)
        .background(Palette.surface)
    }

    private var canChoose: Bool {
        !checking && !label.isEmpty && label.count <= 64 && disk.accessURL != nil
            && disk.inventory != nil && disk.volume.isMounted && !disk.isMap
    }

    private func choose() {
        let scope = disk.scopeID
        let tool = label
        guard let url = FolderAccess.request(
            startingAt: disk.accessURL,
            message: "Choose the data folder for \(tool) inside the current scan.",
            prompt: "Use folder",
            showHidden: true
        ), let index = disk.inventory, disk.scopeID == scope else { return }
        let path = url.standardizedFileURL.path
        checking = true
        message = ""
        Task {
            defer { checking = false }
            let children: ChildIndex
            if let map = disk.childIndex, map.accounts(for: index) {
                children = map
            } else {
                children = await ScanService.childIndex(of: index)
            }
            let allowed = await Self.check(
                path, in: index, children: children, home: model.userHome, folders: disk.toolFolders
            )
            guard disk.inventory?.generation == index.generation, disk.scopeID == scope else { return }
            if allowed {
                disk.toolFolders[path] = tool
                name = ""
                model.saveRecords()
            } else {
                message = "Choose a scanned tool folder that isn’t already included or inside another tool."
            }
        }
    }

    nonisolated private static func check(
        _ path: String, in index: Inventory, children: ChildIndex, home: String, folders: [String: String]
    ) async -> Bool {
        ToolStorage.acceptsFolder(path, in: index, children: children, home: home, existing: folders)
    }
}
