//
//  FilterBar.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

/// The controls above the results.
///
/// Every one of them filters the index that has already been read, so nothing
/// here starts a scan, and changing your mind costs a few milliseconds rather
/// than a walk of the disk.
struct FilterBar: View {

    @Bindable var model: AppModel
    @State private var isChoosingDate = false
    @State private var customDate = Date()

    var body: some View {
        VStack(spacing: 7) {
            HStack(spacing: 10) {
                search
                Spacer(minLength: 0)
                sortMenu
            }
            HStack(spacing: 10) {
                ageMenu
                sizeMenu
                kindMenu
                elsewhereMenu
                Spacer(minLength: 0)
                if model.query.isFiltering {
                    Button("Clear") {
                        model.query = FileQuery()
                        model.runQuery()
                    }
                    .buttonStyle(.bopQuiet)
                }
            }
        }
        .popover(isPresented: $isChoosingDate) {
            datePicker
        }
    }

    // MARK: - Search

    private var search: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Palette.inkFaint)
            TextField(model.searchPrompt, text: $model.query.searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .onChange(of: model.query.searchText) { model.runQuery() }
            if !model.query.searchText.isEmpty {
                Button {
                    model.query.searchText = ""
                    model.runQuery()
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.inkFaint)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Palette.surface)
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Palette.cardEdge, lineWidth: 1)
                }
        }
        .frame(maxWidth: 320)
    }

    // MARK: - Menus

    private var ageMenu: some View {
        FilterMenu(title: "Last changed", value: ageLabel, isActive: model.query.age != .any) {
            choice("Any time", isOn: model.query.age == .any) { set(.any) }
            Divider()
            ForEach([3, 6, 12, 24], id: \.self) { months in
                choice(monthsLabel(months), isOn: model.query.age == .olderThan(months: months)) {
                    set(.olderThan(months: months))
                }
            }
            Divider()
            Button("Before a date…") { isChoosingDate = true }
            // Its own choice, never folded into "older than": a file whose
            // date nobody knows is not an old file.
            choice("Unknown date", isOn: model.query.age == .unknown) { set(.unknown) }
        }
    }

    private var sizeMenu: some View {
        FilterMenu(
            title: "File size",
            value: sizeLabel,
            isActive: model.query.minimumBytes > 0
        ) {
            choice("Any size", isOn: model.query.minimumBytes == 0) { setSize(0) }
            Divider()
            ForEach(Self.sizeSteps, id: \.self) { bytes in
                choice("At least \(ByteText.short(bytes))", isOn: model.query.minimumBytes == bytes) {
                    setSize(bytes)
                }
            }
        }
    }

    private var kindMenu: some View {
        FilterMenu(title: "Kind", value: kindLabel, isActive: model.query.kinds != nil) {
            choice("Any kind", isOn: model.query.kinds == nil) {
                model.query.kinds = nil
                model.runQuery()
            }
            Divider()
            ForEach(FileKind.allCases, id: \.self) { kind in
                choice(kind.label, isOn: model.query.kinds?.contains(kind) == true) {
                    var kinds = model.query.kinds ?? []
                    if kinds.contains(kind) { kinds.remove(kind) } else { kinds.insert(kind) }
                    model.query.kinds = kinds.isEmpty ? nil : kinds
                    model.runQuery()
                }
            }
        }
    }

    /// Where else this file turns up. The wording says what is compared,
    /// every time it is offered.
    private var elsewhereLabel: String {
        guard let other = model.query.comparisonDisk else { return model.query.elsewhere.label }
        let name = model.disks.first(where: { $0.identity == other })?.volume.name ?? "other disk"
        return model.query.elsewhere == .nowhereElse ? "No match on \(name)" : "Also on \(name)"
    }

    private var elsewhereMenu: some View {
        FilterMenu(
            title: "Elsewhere",
            value: elsewhereLabel,
            isActive: model.query.elsewhere != .any
        ) {
            ForEach(FileQuery.Elsewhere.allCases, id: \.self) { rule in
                let selected = model.query.comparisonDisk == nil && model.query.elsewhere == rule
                choice(rule.label, isOn: selected) {
                    model.query.elsewhere = rule
                    model.query.comparisonDisk = nil
                    model.runQuery()
                }
            }
            Divider()
            Text("Matched by name, size and date. Never by contents.")
        }
    }

    private var sortMenu: some View {
        FilterMenu(title: "Sort", value: model.query.sort.label, isActive: false) {
            ForEach(FileQuery.Sort.allCases, id: \.self) { sort in
                choice(sort.label, isOn: model.query.sort == sort) {
                    model.query.sort = sort
                    model.runQuery()
                }
            }
            Divider()
            choice("Include hidden files", isOn: model.query.includeHidden) {
                model.query.includeHidden.toggle()
                model.runQuery()
            }
        }
    }

    private var datePicker: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Show files last changed before")
                .font(.display(13, .semibold))
            DatePicker("", selection: $customDate, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .labelsHidden()
            Text("The chosen day itself is not included.")
                .font(.system(size: 11))
                .foregroundStyle(Palette.inkFaint)
            Button("Apply") {
                set(.before(customDate))
                isChoosingDate = false
            }
            .buttonStyle(.bopFilled)
        }
        .padding(16)
        .frame(width: 300)
    }

    // MARK: -

    /// Round numbers in the units the sizes are shown in: the app counts in
    /// powers of 1024, so the steps do too and read back exactly as they were
    /// chosen — "at least 1 GiB", never "at least 1.07 GiB".
    private static let sizeSteps: [Int64] = [
        1 << 20, 100 << 20, 1 << 30, 5 << 30,
    ]

    private func set(_ age: FileQuery.Age) {
        model.query.age = age
        model.runQuery()
    }

    private func setSize(_ bytes: Int64) {
        model.query.minimumBytes = bytes
        model.runQuery()
    }

    private func monthsLabel(_ months: Int) -> String {
        switch months {
        case 12: "More than 1 year ago"
        case 24: "More than 2 years ago"
        default: "More than \(months) months ago"
        }
    }

    private var ageLabel: String {
        switch model.query.age {
        case .any: "Any time"
        case .olderThan(let months): monthsLabel(months)
        case .before(let date): "Before \(date.formatted(date: .abbreviated, time: .omitted))"
        case .between(let from, _): "In \(Calendar.current.component(.year, from: from))"
        case .unknown: "Unknown date"
        }
    }

    private var sizeLabel: String {
        model.query.minimumBytes == 0 ? "Any size" : "≥ \(ByteText.short(model.query.minimumBytes))"
    }

    private var kindLabel: String {
        guard let kinds = model.query.kinds else { return "Any kind" }
        if kinds.isEmpty { return "Nothing selected" }
        if kinds.count == 1, let only = kinds.first { return only.label }
        return "\(kinds.count) kinds"
    }

    private func choice(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button {
            action()
        } label: {
            Label(title, systemImage: isOn ? "checkmark" : "")
        }
    }
}

/// A labelled pop-up. The label keeps the value beside the title, so a
/// filtered list can never look like an unfiltered one.
///
/// The label is one `Text` built by concatenation rather than a stack of
/// views: a borderless `Menu` on macOS renders only the first element of a
/// composed label, which quietly reduced every one of these to its title and
/// hid what the filter was actually set to.
private struct FilterMenu<Content: View>: View {
    let title: String
    let value: String
    let isActive: Bool
    @ViewBuilder var content: Content

    var body: some View {
        Menu {
            content
        } label: {
            label
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.leading, 8)
        .padding(.trailing, 8)
        .padding(.vertical, 5)
        .background {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isActive ? Palette.accentSoft : Color.clear)
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(
                            isActive ? Palette.accentEdge : Palette.cardEdge,
                            lineWidth: 1
                        )
                }
        }
    }

    private var label: Text {
        if !isActive && title != "Sort" {
            return Text(title + "  ⌄").font(.system(size: 12)).foregroundColor(Palette.inkSoft)
        }
        return Text("\(title)  ")
            .font(.system(size: 12))
            .foregroundColor(Palette.inkFaint)
            + Text(value)
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(isActive ? Palette.accent : Palette.ink)
            + Text("  ⌄")
            .font(.system(size: 12))
            .foregroundColor(Palette.inkFaint)
    }
}
