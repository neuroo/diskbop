//
//  CoverageBar.swift
//  DiskBopKit
//

import DiskBopCore
import SwiftUI

struct CoverageBar: View {
    let model: AppModel
    let disk: Disk
    @State private var showDetails = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle.fill").foregroundStyle(Palette.warning)
            Text("Partial scan").fontWeight(.semibold)
            if let index = disk.inventory {
                Text(summary(index)).foregroundStyle(Palette.inkSoft).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button("Scan details…") { showDetails = true }.buttonStyle(.link)
        }
        .font(.system(size: 12))
        .foregroundStyle(Palette.ink)
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
        .background(Palette.warning.opacity(0.08))
        .sheet(isPresented: $showDetails) {
            ScanDetails(model: model, disk: disk)
        }
    }

    private func summary(_ index: Inventory) -> String {
        if disk.stoppedAtEntryLimit || index.stoppedEarly {
            return "Item limit reached. Some files are missing from these totals."
        }
        let count = index.unreadable.count
        if count == 0 { return "Some folders could not be read." }
        return count == 1 ? "One folder couldn’t be read." : "\(count.formatted()) folders couldn’t be read."
    }
}

struct ScanDetails: View {
    let model: AppModel
    let disk: Disk
    @Environment(\.dismiss) private var dismiss
    @State private var limit: Int?
    @State private var revealed = 50

    private var canScan: Bool {
        !disk.isMap && disk.volume.isMounted && disk.accessURL != nil && !disk.isEjecting
            && !model.isTrashing && model.offloadRun == nil && disk.phase == nil && !model.underMemoryPressure
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Scan details").font(.display(20))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let index = disk.inventory {
                Text("\(disk.volume.name) · \(index.liveCount.formatted()) items indexed")
                    .foregroundStyle(Palette.inkSoft).lineLimit(1)
                if disk.stoppedAtEntryLimit || index.stoppedEarly { ceiling(index) }
                if !index.unreadable.isEmpty { skipped(index) }
                if canScan {
                    Divider()
                    HStack {
                        Button("Choose a folder…") { choose(nil) }
                        Spacer()
                        Button(limit == nil ? "Scan again" : "Apply & rescan") { rescan() }
                            .buttonStyle(.bopSoft)
                    }
                }
            } else {
                Text("This scan is no longer available.").foregroundStyle(Palette.inkSoft)
            }
        }
        .padding(22)
        .frame(width: 560, alignment: .leading)
        .background(Palette.surface)
        .foregroundStyle(Palette.ink)
    }

    private func ceiling(_ index: Inventory) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Item limit reached", systemImage: "gauge.with.dots.needle.67percent")
                .font(.headline)
            Text("Some folders are missing from the totals. A larger limit uses more memory. "
                + "You can also scan just one folder.")
                .fixedSize(horizontal: false, vertical: true)
            if canScan {
                Picker("Limit per disk", selection: Binding(
                    get: { limit ?? model.settings.maximumEntries }, set: { limit = $0 }
                )) {
                    ForEach(Settings.entryLimits, id: \.self) { value in
                        Text("\(value.formatted()) items").tag(value)
                    }
                }
                .fixedSize()
                let memory = ByteText.short(Int64(index.memoryFootprint))
                Text("The file index holds \(memory) of names and metadata.")
                    .font(.caption).foregroundStyle(Palette.inkSoft)
            }
        }
    }

    private func skipped(_ index: Inventory) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            let count = index.unreadable.count.formatted()
            Label("Skipped folders (\(count))", systemImage: "folder.badge.questionmark")
                .font(.headline)
            Text("You can choose a folder to scan it separately. Some folders stay restricted by macOS.")
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(index.unreadable.prefix(revealed), id: \.node) { hole in
                        if hole.node >= 0, Int(hole.node) < index.count {
                            row(hole, path: index.path(of: Int(hole.node)))
                            Divider()
                        }
                    }
                    if revealed < index.unreadable.count {
                        Button("Show more") { revealed += 50 }.buttonStyle(.link).padding(.top, 8)
                    }
                }
            }
            .frame(height: min(212, CGFloat(index.unreadable.count) * 56))
        }
    }

    private func row(_ hole: Inventory.UnreadableDirectory, path: String) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(path).font(.system(size: 12, weight: .medium))
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(path)
                Text(hole.reason).font(.caption).foregroundStyle(Palette.inkSoft)
            }
            Spacer(minLength: 0)
            if canScan, hole.errorCode == EPERM || hole.errorCode == EACCES {
                Button("Choose…") { choose(URL(filePath: path, directoryHint: .isDirectory)) }
                    .buttonStyle(.link)
                    .help("Choose this folder for a separate scan")
            }
        }
        .padding(.vertical, 8)
    }

    private func choose(_ url: URL?) {
        guard canScan else { return }
        dismiss()
        model.requestAccess(for: disk, wholeDisk: false, startingAt: url)
    }

    private func rescan() {
        guard canScan else { return }
        if let limit {
            model.settings.maximumEntries = limit
            model.saveRecords()
        }
        let owner = disk.scopeID
        dismiss()
        Task {
            guard disk.scopeID == owner, model.selectedDisk === disk else { return }
            await model.scan(disk)
        }
    }
}
