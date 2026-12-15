//
//  LeftoverSheet.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

/// What an app left in your Library, asked of one app you are looking at.
///
/// Deliberately not a tab of its own. DiskBop is a way of looking at a disk,
/// and this is a question about one item on it — the same shape as "show this
/// in Finder" rather than a second mode with its own list of apps. You are
/// already looking at the app; this says what else belongs to it.
///
/// Nothing here deletes. Ticked items go into the same review list as
/// everything else, through the same sheet, to the Trash.
struct LeftoverSheet: View {

    let model: AppModel
    let disk: Disk
    /// The app itself, as the index has it.
    let app: LeftoverScan.App
    @Binding var isShowing: Bool

    @State private var found: [AppLeftovers.Item] = []
    @State private var chosen: Set<String> = []
    @State private var isLooking = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(Palette.cardEdge)
            if isLooking {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(40)
            } else if found.isEmpty {
                nothing
            } else {
                list
            }
            Divider().overlay(Palette.cardEdge)
            footer
        }
        .frame(width: 620, height: 520)
        .background(Palette.surface)
        .task {
            found = await LeftoverScan.find(app)
            // Only the app's own housekeeping is ticked to begin with.
            // Anything that might be somebody's own work is left for them to
            // choose, which is the whole difference between this and a
            // cleaner.
            chosen = Set(found.filter { !$0.kind.mayHoldPersonalData }.map(\.path))
            isLooking = false
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("What “\(app.name)” left behind")
                .font(.display(17, .semibold))
                .foregroundStyle(Palette.ink)
            Text(subtitle)
                .font(.system(size: 12.5))
                .foregroundStyle(Palette.inkSoft)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
    }

    private var subtitle: String {
        guard !isLooking else { return "Looking through your Library…" }
        guard !found.isEmpty else { return "Nothing outside the app itself." }
        let total = ByteText.short(found.reduce(0) { $0 + $1.allocated })
        return "\(Count.items(found.count)) in your Library, \(total). "
            + "Moving the app does not move these."
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(found) { item in
                    row(item)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
    }

    private func row(_ item: AppLeftovers.Item) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Toggle("Choose \(item.name)", isOn: Binding(
                get: { chosen.contains(item.path) },
                set: { wanted in
                    if wanted { chosen.insert(item.path) } else { chosen.remove(item.path) }
                }
            ))
            .toggleStyle(.tickBox)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.kind.label)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Palette.ink)
                    if item.kind.mayHoldPersonalData {
                        Text("May hold your own files")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Palette.warning)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background { Capsule().fill(Palette.warning.opacity(0.14)) }
                    }
                }
                Text(item.path)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkFaint)
                    .lineLimit(1)
                    .truncationMode(.head)
            }

            Spacer(minLength: 8)

            Text(ByteText.short(item.allocated))
                .font(.system(size: 13, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(Palette.ink)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(chosen.contains(item.path) ? Palette.accentSoft : .clear)
        }
    }

    private var nothing: some View {
        EmptyState(
            title: "No related items found",
            detail: "DiskBop checked the Library folders it could read."
        )
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if !found.isEmpty {
                Text("\(chosen.count) chosen")
                    .font(.display(13, .semibold))
                    .foregroundStyle(Palette.ink)
                Text(ByteText.short(found.filter { chosen.contains($0.path) }
                    .reduce(0) { $0 + $1.allocated }))
                    .font(.system(size: 13))
                    .monospacedDigit()
                    .foregroundStyle(Palette.inkSoft)
            }
            Spacer()
            Button("Close") { isShowing = false }
                .buttonStyle(.bopQuiet)
            Button("Add to review") {
                guard model.selectedDisk === disk, disk.allowsFileChanges else { return }
                model.review.add(LeftoverScan.items(
                    found.filter { chosen.contains($0.path) }
                ))
                isShowing = false
            }
            .buttonStyle(.bopFilled)
            .disabled(chosen.isEmpty || model.selectedDisk !== disk || !disk.allowsFileChanges)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
    }
}
