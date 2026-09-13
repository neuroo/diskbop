//
//  SaveMapSheet.swift
//  DiskBop
//

import SwiftUI

/// Saving a disk map, with the warning first.
///
/// A map is a list of somebody's file names. Whoever saves one should know
/// that before it leaves their Mac, which is why this sheet exists at all
/// rather than going straight to a save panel.
struct SaveMapSheet: View {

    let model: AppModel
    let disk: Disk

    @Environment(\.dismiss) private var dismiss
    @State private var from = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "envelope.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(Palette.accent)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Save a map of \(disk.volume.name)")
                        .font(.display(17, .semibold))
                        .foregroundStyle(Palette.ink)
                    Text(DiskMapService.warning)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.inkSoft)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 10) {
                Text("From")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.ink)
                TextField("This Mac", text: $from)
                    .textFieldStyle(.roundedBorder)
            }
            Text("The name goes in the map, so the person opening it knows who sent it. "
                + "Nothing else about this Mac travels with it.")
                .font(.system(size: 11))
                .foregroundStyle(Palette.inkFaint)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.bopQuiet)
                    .keyboardShortcut(.cancelAction)
                Button("Save a map…") {
                    DiskMapService.save(disk, from: from.isEmpty ? model.thisMacName : from)
                    dismiss()
                }
                .buttonStyle(.bopFilled)
            }
        }
        .padding(24)
        .frame(width: 460)
        .background(Palette.card)
        .onAppear { if from.isEmpty { from = model.thisMacName } }
    }
}
