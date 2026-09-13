//
//  FlaggedListSheet.swift
//  DiskBop
//

import AppKit
import SwiftUI
import DiskBopCore

/// A list somebody flagged in a map of this disk, opened on the Mac the map
/// came from.
///
/// It is the other half of the round trip: they looked through a map of your
/// disk and wrote down what looked big, and this puts each of those items back
/// in front of you against what is actually there now. Nothing is chosen for
/// you — every row has its own Choose button, and there is no "choose all",
/// because a list written by someone else is a suggestion and not an
/// instruction.
struct FlaggedListSheet: View {

    let model: AppModel
    let disk: Disk

    @Environment(\.dismiss) private var dismiss
    @State private var entries: [FlaggedList.Entry] = []
    @State private var header = ""
    @State private var didOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(header.isEmpty ? "Open a list" : header)
                .font(.display(16, .semibold))
                .foregroundStyle(Palette.ink)
                .fixedSize(horizontal: false, vertical: true)

            if entries.isEmpty {
                Text("Nothing in that file looked like a DiskBop list.")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.inkSoft)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(entries) { entry in
                            row(entry)
                            Divider().overlay(Palette.cardEdge.opacity(0.6))
                        }
                    }
                }
                .frame(maxHeight: 340)
            }

            HStack {
                Text("Nothing here moves anything. Chosen items go to the review list.")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkFaint)
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.bopFilled)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 560)
        .background(Palette.card)
        .task {
            guard !didOpen else { return }
            didOpen = true
            open()
        }
    }

    private func row(_ entry: FlaggedList.Entry) -> some View {
        let found = resolve(entry)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                Text(entry.path)
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.inkFaint)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 2) {
                Text(found.map { ByteText.short($0.size) } ?? "not found")
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(found == nil ? Palette.warning : Palette.ink)
                if let found, entry.hasChanged(from: found.size) {
                    Text("changed since")
                        .font(.system(size: 10))
                        .foregroundStyle(Palette.warning)
                }
            }
            Button("Choose") { choose(found) }
                .buttonStyle(.bopSoft)
                .disabled(found == nil)
        }
        .padding(.vertical, 8)
    }

    /// What is at that path on this Mac now.
    private func resolve(_ entry: FlaggedList.Entry) -> (node: Int32, size: Int64)? {
        guard let inventory = disk.inventory, let children = disk.childIndex,
              let node = children.node(for: entry.path, in: inventory),
              !inventory.flags(of: Int(node)).contains(.removed) else { return nil }
        return (node, inventory.allocatedSize[Int(node)])
    }

    private func choose(_ found: (node: Int32, size: Int64)?) {
        guard let found, let inventory = disk.inventory else { return }
        guard !model.review.contains(node: found.node, in: inventory) else { return }
        model.review.toggle(node: found.node, in: inventory)
    }

    private func open() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.plainText]
        panel.message = "Choose a list somebody sent back."
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else {
            dismiss()
            return
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            dismiss()
            return
        }
        entries = FlaggedList.entries(from: text)
        header = Self.headline(of: text, count: entries.count)
    }

    /// The first line as it was written, so it is their words and not ours.
    private static func headline(of text: String, count: Int) -> String {
        guard let first = text.split(separator: "\n").first, first.contains("flagged") else {
            return "\(Count.items(count)) flagged"
        }
        return String(first)
    }
}
