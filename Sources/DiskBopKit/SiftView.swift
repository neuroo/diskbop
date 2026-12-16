//
//  SiftView.swift
//  DiskBop
//

import AppKit
import QuickLookUI
import SwiftUI
import DiskBopCore

/// One picture at a time, three keys, and the facts beside it.
///
/// A grid needs a click per photo, which is why nobody gets through a thousand
/// of them. Sift is ← → to move, Space to choose, K to mark as looked at. The
/// chosen ones go into the same review list as everywhere else, and nothing
/// moves until the review sheet — pressing Space a hundred times still moves
/// nothing.
struct SiftView: View {

    let model: AppModel
    let disk: Disk
    let revision: UInt64

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// "Shares its storage with…", for the item being looked at.
    ///
    /// Held rather than asked for: the answer is a pass over the whole index,
    /// and asking inside the body ran it on every redraw of a screen somebody
    /// arrows through.
    @State private var sharedPhrase: String?

    private var nodes: [Int32] { model.sift.nodes }
    private var inventory: Inventory? {
        guard model.selectedDisk === disk, let inventory = disk.inventory(at: revision),
              inventory.generation == model.sift.generation else { return nil }
        return inventory
    }

    private var node: Int32? {
        guard model.sift.index >= 0, model.sift.index < nodes.count else { return nil }
        return nodes[model.sift.index]
    }

    var body: some View {
        VStack(spacing: 0) {
            top
            Divider().overlay(Palette.cardEdge)
            if let node, let inventory {
                preview(node, in: inventory)
                facts(node, in: inventory)
                filmstrip(in: inventory)
            } else {
                Spacer()
            }
        }
        .background(Palette.surface)
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { move(-1); return .handled }
        .onKeyPress(.rightArrow) { move(1); return .handled }
        .onKeyPress(.space) { choose(); return .handled }
        .onKeyPress(.escape) {
            guard inventory != nil else { return .ignored }
            model.leaveSift()
            return .handled
        }
        .onKeyPress(.delete) { trash(); return .handled }
        .onKeyPress(KeyEquivalent("k")) { markLookedAt(); return .handled }
        .onKeyPress(KeyEquivalent("y"), phases: .down) { press in
            guard press.modifiers.contains(.command) else { return .ignored }
            if let node, let inventory {
                QuickLookPanel.shared.toggle(
                    inventory.path(of: Int(node)),
                    isCloudOnly: inventory.flags(of: Int(node)).contains(.dataless)
                )
            }
            return .handled
        }
        .onDisappear { QuickLookPanel.shared.close() }
    }

    private var top: some View {
        HStack(spacing: 12) {
            Button("Done") { model.leaveSift() }
                .buttonStyle(.bopQuiet)
                .keyboardShortcut(.cancelAction)
            Text(progress)
                .font(.system(size: 12))
                .foregroundStyle(Palette.inkSoft)
            Spacer()
            Text("← → move · Space chooses · K marks as looked at · ⌘Y previews · Esc leaves")
                .font(.system(size: 11))
                .foregroundStyle(Palette.inkFaint)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
    }

    private var progress: String {
        let chosen = ByteText.short(model.review.totalAllocated)
        return "\(model.sift.index + 1) of \(nodes.count) · \(chosen) chosen so far"
    }

    @ViewBuilder
    private func preview(_ node: Int32, in inventory: Inventory) -> some View {
        let at = Int(node)
        let path = inventory.path(of: at)
        if !FileManager.default.fileExists(atPath: path) {
            // The file is not where the index says: an unplugged disk, or
            // something moved since. Its glyph and a plain sentence, rather
            // than an empty rectangle nobody can interpret.
            missing(
                symbol: inventory.fileKind(of: at).symbolName,
                text: "No preview. This file isn't where DiskBop last saw it."
            )
        } else if inventory.flags(of: at).contains(.dataless) {
            missing(
                symbol: "icloud",
                text: "Only in iCloud. Download it in Finder to see it."
            )
        } else {
            QuickLook(url: URL(filePath: path))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .id(node)
                .transition(reduceMotion ? .identity : .opacity)
        }
    }

    private func missing(symbol: String, text: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 40))
                .foregroundStyle(Palette.inkFaint)
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(Palette.inkSoft)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func facts(_ node: Int32, in inventory: Inventory) -> some View {
        let at = Int(node)
        let entry = disk.mediaTable[inventory.fileID[at]]
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text(inventory.name(of: at))
                    .font(.display(15, .semibold))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                if model.review.contains(node: node, in: inventory) {
                    Text("Chosen")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Palette.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background { Capsule().fill(Palette.accentSoft) }
                }
                if entry?.wasLookedAt == true {
                    Label("Looked at", systemImage: "eye.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(Palette.inkFaint)
                }
                Spacer(minLength: 0)
            }
            Text(line(at, in: inventory, entry: entry))
                .font(.system(size: 11))
                .foregroundStyle(Palette.inkSoft)
            if let twin = model.twinPhrase(for: node) {
                Text(twin)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkSoft)
            }
            if let sharedPhrase {
                Text(sharedPhrase)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            stackAction(node)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.vertical, 10)
        // Worked out when the item changes, not while it is being drawn.
        // `sharedStoragePhrase` walks the whole index, and this ran on every
        // redraw of a screen somebody holds an arrow key down on.
        .task(id: node) { sharedPhrase = inventory.sharedStoragePhrase(for: at) }
    }

    private func line(_ at: Int, in inventory: Inventory, entry: MediaTable.Entry?) -> String {
        var parts = [ByteText.short(inventory.allocatedSize[at])]
        if let entry, entry.width > 0 {
            parts.append("\(entry.width) × \(entry.height)")
        }
        if let entry, entry.duration > 0 {
            parts.append(MediaCell.clock(entry.duration))
        }
        if let taken = entry?.takenDate {
            parts.append("taken \(taken.formatted(date: .abbreviated, time: .shortened))")
        }
        if let changed = inventory.modifiedDate(of: at) {
            parts.append("changed \(changed.formatted(date: .abbreviated, time: .omitted))")
        }
        if let opened = entry?.lastOpenedDate {
            parts.append("last opened \(opened.formatted(date: .abbreviated, time: .omitted))")
        } else {
            parts.append("No record of being opened")
        }
        if let camera = entry.flatMap({ disk.mediaTable.string($0.camera) }) {
            parts.append(camera)
        }
        if inventory.flags(of: at).contains(.dataless) { parts.append("only in iCloud") }
        return parts.joined(separator: " · ")
    }

    /// The other members of the stack the current item belongs to.
    ///
    /// A button somebody presses, acting on what is in front of them, and
    /// never on the one they are looking at — which is what keeps "choose the
    /// rest" inside the rule that nothing is ever preselected.
    @ViewBuilder
    private func stackAction(_ node: Int32) -> some View {
        if let stack = model.sift.stacks.first(where: { $0.members.contains(node) }),
           stack.count > 1 {
            let others = stack.members.filter { $0 != node }
            Button("Choose the other \(others.count) for review") {
                model.choose(others, on: disk)
            }
            .buttonStyle(.bopQuiet)
        }
    }

    private func filmstrip(in inventory: Inventory) -> some View {
        ScrollViewReader { scroller in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(nodes.enumerated()), id: \.element) { index, node in
                        Button {
                            model.sift.index = index
                        } label: {
                            Text(inventory.name(of: Int(node)))
                                .font(.system(size: 10))
                                .lineLimit(1)
                                .frame(width: 92)
                                .padding(.vertical, 6)
                                .background {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(index == model.sift.index
                                            ? Palette.accentSoft
                                            : Palette.card)
                                }
                        }
                        .buttonStyle(.plain)
                        .id(node)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 10)
            }
            .onChange(of: model.sift.index) { _, _ in
                guard let node else { return }
                if reduceMotion {
                    scroller.scrollTo(node, anchor: .center)
                } else {
                    withAnimation(.easeOut(duration: 0.15)) { scroller.scrollTo(node, anchor: .center) }
                }
            }
        }
        .frame(height: 52)
        .background(Palette.card)
    }

    // MARK: - Keys

    private func move(_ offset: Int) {
        let next = model.sift.index + offset
        guard inventory != nil, next >= 0, next < nodes.count else { return }
        model.sift.index = next
    }

    /// Choosing does not advance. Advancing after a decision is how a key
    /// pressed twice chooses two things.
    private func choose() {
        guard let node, let inventory else { return }
        model.review.toggle(node: node, in: inventory)
    }

    private func markLookedAt() {
        guard let node, let inventory else { return }
        let already = disk.mediaTable[inventory.fileID[Int(node)]]?.wasLookedAt == true
        model.markLookedAt(node, on: disk, at: already ? nil : Date())
    }

    private func trash() {
        guard inventory != nil, let node, !disk.isMap else { return }
        model.requestTrash([node])
    }
}

/// Quick Look, which is macOS generating the preview and not DiskBop reading
/// the file.
private struct QuickLook: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
        view.autostarts = false
        view.previewItem = url as NSURL
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        guard (view.previewItem as? NSURL) as URL? != url else { return }
        view.previewItem = url as NSURL
    }
}
