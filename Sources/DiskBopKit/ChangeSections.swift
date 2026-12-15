//
//  ChangeSections.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

/// One grouped row for the window nobody was watching, expanded on click.
///
/// It carries a range and never a point in time: the app was not there, and
/// the honest answer is "between these two moments" (rule 8).
struct GapSection<Heading: View>: View {

    let gap: GapReport?
    @Binding var isExpanded: Bool
    @ViewBuilder var heading: (String) -> Heading

    private func summary(_ gap: GapReport) -> String {
        let count = gap.affected ?? gap.changes.count
        let totals = "+\(ByteText.short(gap.bytesAdded))  −\(ByteText.short(gap.bytesRemoved))"
        if count == 0 { return totals }
        let folders = count == 1 ? "1 folder" : "\(count.formatted()) folders"
        let limited = gap.changes.count < count ? " · showing the largest \(gap.changes.count)" : ""
        return totals + " · " + folders + limited + (gap.partial ? " · partial" : "")
    }

    var body: some View {
        if let gap, !gap.isEmpty {
            heading("While DiskBop wasn't running")
            Button {
                isExpanded.toggle()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.inkFaint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(gap.sentence)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Palette.ink)
                        Text(summary(gap))
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.inkFaint)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                ForEach(gap.changes) { change in
                    ChangeRow(change: change, since: gap.from)
                    Divider().overlay(Palette.cardEdge.opacity(0.6)).padding(.leading, 46)
                }
            }
        }
    }
}

/// What went away, from the week of testimony rather than from a snapshot: a
/// file that arrived and left between two snapshots is invisible to a diff and
/// is exactly what somebody is looking for.
struct DisappearedSection<Heading: View>: View {

    let model: AppModel
    let disk: Disk
    let records: [FileChange]
    @Binding var search: String
    @ViewBuilder var heading: (String) -> Heading

    var body: some View {
        let gone = records
        heading("What disappeared")
        if disk.changeLog.isEmpty {
            Text("Nothing has disappeared in the last week that DiskBop noticed.")
                .font(.system(size: 12))
                .foregroundStyle(Palette.inkFaint)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
        } else {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(Palette.inkFaint)
                TextField("Search what went", text: $search)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background {
                Capsule().fill(Palette.surface).overlay {
                    Capsule().strokeBorder(Palette.cardEdge, lineWidth: 1)
                }
            }
            .frame(maxWidth: 300, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.bottom, 6)

            ForEach(gone) { record in
                GoneRow(record: record) { model.reveal(parentOf: record) }
                Divider().overlay(Palette.cardEdge.opacity(0.6)).padding(.leading, 46)
            }
            if gone.isEmpty {
                Text("Nothing matching that went, in the last week.")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.inkFaint)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            }
        }
    }
}
