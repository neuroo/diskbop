//
//  AllowanceSheet.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

/// A path, so a sheet can be presented for one.
struct AllowancePath: Identifiable, Hashable {
    let path: String
    var id: String { path }
}

/// Giving one folder an allowance.
///
/// Envelope budgeting for disk space: a number you asked to be told about.
/// Nothing is deleted by it and nothing is chosen for review — going over an
/// allowance is information, and what to do about it is the owner's decision.
struct AllowanceSheet: View {

    let model: AppModel
    let disk: Disk
    let path: String

    @Environment(\.dismiss) private var dismiss
    @State private var choice: Int64 = 10
    @State private var custom = ""
    @State private var isCustom = false

    private var name: String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    /// What the folder is using now, so the figure being set has something to
    /// sit against.
    private var used: Int64? {
        guard let inventory = disk.inventory, let children = disk.childIndex,
              let node = children.node(for: path, in: inventory) else { return nil }
        return inventory.allocatedSize[Int(node)]
    }

    private var bytes: Int64? {
        guard isCustom else { return choice * 1_073_741_824 }
        guard let value = Double(custom.replacingOccurrences(of: ",", with: ".")), value > 0 else {
            return nil
        }
        return Int64(value * 1_073_741_824)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Give “\(name)” an allowance")
                    .font(.display(17, .semibold))
                    .foregroundStyle(Palette.ink)
                Text(path)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkFaint)
                    .lineLimit(2)
                    .truncationMode(.middle)
                if let used {
                    Text("It holds \(ByteText.short(used)) today.")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.inkSoft)
                }
            }

            picker

            Text("DiskBop will say when this folder goes over. Nothing is moved, "
                + "and nothing is chosen for review.")
                .font(.system(size: 11))
                .foregroundStyle(Palette.inkFaint)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                if disk.allowances[path] != nil {
                    Button("Remove") {
                        model.setAllowance(nil, forPath: path, on: disk)
                        dismiss()
                    }
                    .buttonStyle(.bopQuiet)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.bopQuiet)
                    .keyboardShortcut(.cancelAction)
                Button("Give it an allowance") {
                    if let bytes { model.setAllowance(bytes, forPath: path, on: disk) }
                    dismiss()
                }
                .buttonStyle(.bopFilled)
                .disabled(bytes == nil || isFull)
            }
            if isFull {
                Text("This disk already has \(Allowances.maximumPerDisk) allowances, "
                    + "which is as many as DiskBop keeps.")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.warning)
            }
        }
        .padding(24)
        .frame(width: 420)
        .background(Palette.card)
        .onAppear {
            guard let existing = disk.allowances[path] else { return }
            let gibibytes = existing / 1_073_741_824
            if Allowances.suggestions.contains(gibibytes) {
                choice = gibibytes
            } else {
                isCustom = true
                custom = "\(Double(existing) / 1_073_741_824)"
            }
        }
    }

    private var isFull: Bool {
        disk.allowances[path] == nil && disk.allowances.count >= Allowances.maximumPerDisk
    }

    private var picker: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Allowance", selection: $choice) {
                ForEach(Allowances.suggestions, id: \.self) { value in
                    Text("\(value) GiB").tag(value)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(isCustom)

            HStack(spacing: 8) {
                Toggle("A custom amount", isOn: $isCustom)
                    .toggleStyle(.checkbox)
                TextField("GiB", text: $custom)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 90)
                    .disabled(!isCustom)
                Text("GiB")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.inkSoft)
            }
        }
    }
}

/// Every allowance on one disk, with what each one is using.
struct AllowanceListSheet: View {

    let model: AppModel
    let disk: Disk

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Allowances on \(disk.volume.name)")
                .font(.display(17, .semibold))
                .foregroundStyle(Palette.ink)

            if disk.allowances.isEmpty {
                Text("No folder here has an allowance yet. Right-click a folder in the "
                    + "list and choose “Give this folder an allowance…”.")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(disk.allowanceReadings) { reading in
                            row(reading)
                            Divider().overlay(Palette.cardEdge.opacity(0.6))
                        }
                    }
                }
                .frame(maxHeight: 300)
            }

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.bopFilled)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520)
        .background(Palette.card)
    }

    private func row(_ reading: Allowances.Reading) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(reading.name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.ink)
                Text(reading.path)
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.inkFaint)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 12)
            Text(Allowances.phrase(reading))
                .font(.system(size: 12))
                .foregroundStyle(reading.isOver ? Palette.warning : Palette.inkSoft)
            Button("Remove") {
                model.setAllowance(nil, forPath: reading.path, on: disk)
            }
            .buttonStyle(.bopQuiet)
        }
        .padding(.vertical, 8)
    }
}
