//
//  Breadcrumbs.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

/// Where you are, and the way back out.
///
/// The whole trail is shown rather than just the current folder, because the
/// question someone is answering while they dig — "so where is all this
/// actually sitting" — is about the path, not the leaf. Long trails collapse
/// in the middle: the root and the last few are what orient you.
struct Breadcrumbs: View {

    let model: AppModel
    let inventory: Inventory

    /// Shown in full up to this many; beyond it the middle is elided.
    private static let visible = 4

    private var crumbs: [Int32] {
        let trail = model.trail
        guard trail.count > Self.visible else { return trail }
        return [trail[0]] + trail.suffix(Self.visible - 1)
    }

    private var isElided: Bool { model.trail.count > Self.visible }

    var body: some View {
        HStack(spacing: 4) {
            Button {
                model.goUp()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(model.canGoUp ? Palette.accent : Palette.inkFaint)
            .disabled(!model.canGoUp)
            .help("Back to the folder above")

            ForEach(Array(crumbs.enumerated()), id: \.element) { position, node in
                if position > 0 {
                    separator
                    if isElided, position == 1 {
                        Text("…").foregroundStyle(Palette.inkFaint)
                        separator
                    }
                }
                crumb(node, isLast: node == model.trail.last)
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 12))
    }

    private var separator: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 8, weight: .semibold))
            .foregroundStyle(Palette.inkFaint)
    }

    private func crumb(_ node: Int32, isLast: Bool) -> some View {
        Button {
            model.open(folder: node)
        } label: {
            Text(node == 0 ? inventory.root.lastPathComponent : inventory.name(of: Int(node)))
                .font(.system(size: 12, weight: isLast ? .semibold : .regular))
                .foregroundStyle(isLast ? Palette.ink : Palette.accent)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isLast)
        .contextMenu {
            if let disk = model.selectedDisk, node > 0 {
                ItemCommands(actions: ItemActions(model, disk, inventory, node), showsOpen: !isLast)
            }
        }
    }
}
