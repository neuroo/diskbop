//
//  ReadDatesSheet.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

/// The opt-in that lets DiskBop open photos to read their headers.
///
/// It says what it will do in the sentence above the button, counts the files
/// first, and warns when the disk is one that will be slow about it. Nothing
/// happens until the button is pressed, and it is offered only where Spotlight
/// has no record for the location.
struct ReadDatesSheet: View {

    let model: AppModel
    let disk: Disk
    let items: [MediaSet.Item]
    /// Which index those node numbers belong to. Carried from the set rather
    /// than read from the disk when the button is pressed, because the point
    /// is to notice that the two have stopped agreeing.
    let generation: UInt64

    @Environment(\.dismiss) private var dismiss
    @State private var progress = 0
    @State private var isWorking = false
    @State private var outcome: HeaderReader.Outcome?

    private var toRead: [MediaSet.Item] { items.filter { !$0.isCloudOnly } }
    private var inCloud: Int { items.count - toRead.count }

    private var whereAt: String {
        guard let inventory = disk.inventory else { return disk.volume.name }
        return model.query.scope == 0
            ? disk.volume.name
            : inventory.name(of: Int(model.query.scope))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Read dates from the files")
                .font(.display(17, .semibold))
                .foregroundStyle(Palette.ink)

            Text("DiskBop will open each photo and video in \(whereAt) to read the date it was "
                + "taken, the camera and the size of the picture. It reads the start of each "
                + "file, not the picture itself, and keeps only those values. "
                + "\(toRead.count.formatted()) files.")
                .font(.system(size: 12))
                .foregroundStyle(Palette.inkSoft)
                .fixedSize(horizontal: false, vertical: true)

            if disk.volume.mediaKind == .rotational {
                Text("This is a hard disk. Reading \(toRead.count.formatted()) files may take "
                    + "several minutes.")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if inCloud > 0 {
                Text("\(inCloud.formatted()) files only in iCloud will not be read, because "
                    + "reading one would download it.")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkFaint)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if isWorking {
                CapacityBar(fraction: Double(progress) / Double(max(toRead.count, 1)))
                Text("\(progress.formatted()) of \(toRead.count.formatted())")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkSoft)
            }
            if let outcome {
                Text(summary(outcome))
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.ink)
            }

            HStack {
                Spacer()
                Button(isWorking ? "Stop" : "Cancel") {
                    if isWorking { model.stopReadingDates() } else { dismiss() }
                }
                .buttonStyle(.bopQuiet)
                Button(outcome == nil ? "Read the dates" : "Done") {
                    if outcome == nil { start() } else { dismiss() }
                }
                .buttonStyle(.bopFilled)
                .disabled(isWorking || toRead.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 460)
        .background(Palette.card)
    }

    private func summary(_ outcome: HeaderReader.Outcome) -> String {
        var line = "Read \(outcome.reads.count.formatted()) files."
        if outcome.skippedCloudOnly > 0 {
            line += " \(outcome.skippedCloudOnly.formatted()) files only in iCloud were not read."
        }
        if outcome.failed > 0 { line += " \(outcome.failed.formatted()) could not be read." }
        if outcome.wasStopped { line += " Stopped." }
        return line
    }

    private func start() {
        isWorking = true
        Task {
            outcome = await model.readDates(
                for: disk, items: items, generation: generation
            ) { done in
                progress = done
            }
            isWorking = false
        }
    }
}
