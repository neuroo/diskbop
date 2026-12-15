//
//  YearSheet.swift
//  DiskBop
//

import AppKit
import SwiftUI
import DiskBopCore

/// The year in files: what DiskBop watched happen on one disk.
///
/// Six tiles, every one of them a figure that came from a snapshot, the change
/// ring or the capacity log, and every one labelled as something DiskBop
/// noticed rather than something that is definitively true. No streaks, no
/// scores, nothing to post.
struct YearSheet: View {

    let model: AppModel
    let disk: Disk

    @Environment(\.dismiss) private var dismiss
    @State private var recap: YearInFiles.Recap?
    @State private var isLoading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if isLoading {
                ProgressView().frame(maxWidth: .infinity, minHeight: 128)
            } else if let recap {
                tiles(recap)
                footer(recap)
            } else {
                notEnough
            }
        }
        .frame(width: 620)
        .background(Palette.card)
        .task(id: disk.historyRevision) {
            isLoading = true
            let scope = disk.scopeID
            await model.loadChangesIfNeeded(on: disk)
            guard !Task.isCancelled, scope == disk.scopeID else { return }
            let loaded = await HistoryReader(disk).year(changes: disk.changeLog, inventory: disk.inventory)
            guard !Task.isCancelled, scope == disk.scopeID else { return }
            recap = loaded
            isLoading = false
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "calendar").font(.largeTitle).foregroundStyle(Palette.inkSoft)
            VStack(alignment: .leading, spacing: 3) {
                Text("\(disk.volume.name) this year")
                    .font(.display(20, .bold))
                    .foregroundStyle(Palette.ink)
                if !isLoading, let recap {
                    Text(window(recap))
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.inkSoft)
                }
            }
            Spacer()
        }
        .padding(24)
    }

    private func window(_ recap: YearInFiles.Recap) -> String {
        let from = recap.from.formatted(date: .abbreviated, time: .omitted)
        let to = recap.to.formatted(date: .abbreviated, time: .omitted)
        return "Everything DiskBop noticed between \(from) and \(to) — \(recap.days) days."
    }

    private func tiles(_ recap: YearInFiles.Recap) -> some View {
        LazyVGrid(
            columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
            spacing: 12
        ) {
            Tile(
                title: "Added",
                figure: ByteText.short(recap.added),
                detail: "the disk grew by this much, adding up the days it went up"
            )
            Tile(
                title: "Removed",
                figure: ByteText.short(recap.removed),
                detail: "and shrank by this much, adding up the days it went down"
            )
            Tile(
                title: "Net",
                figure: "\(recap.net < 0 ? "−" : "+")\(ByteText.short(abs(recap.net)))",
                detail: recap.net < 0 ? "less than at the start" : "more than at the start"
            )
            Tile(
                title: "Busiest day",
                figure: recap.busiest.map { $0.day.formatted(date: .abbreviated, time: .omitted) }
                    ?? "None",
                detail: recap.busiest.map {
                    "\($0.bytes < 0 ? "−" : "+")\(ByteText.short(abs($0.bytes))), "
                        + "the biggest change from one day to the next"
                } ?? "nothing moved enough to stand out"
            )
            Tile(
                title: "Grew most",
                figure: recap.grew?.name ?? "Nothing",
                detail: recap.grew.map { "up \(ByteText.short($0.bytes)) over the whole window" }
                    ?? "no folder grew that DiskBop noticed"
            )
            Tile(
                title: "Shrank most",
                figure: recap.shrank?.name ?? "Nothing",
                detail: recap.shrank.map { "down \(ByteText.short($0.bytes)) over the whole window" }
                    ?? "no folder shrank that DiskBop noticed"
            )
            Tile(
                title: "Moved to the Trash through DiskBop",
                figure: recap.trashed?.name ?? "Nothing",
                detail: recap.trashed.map { ByteText.short($0.bytes) }
                    ?? "you have not moved anything from here"
            )
            Tile(
                title: "Oldest file",
                figure: recap.oldest?.name ?? "Unknown",
                detail: recap.oldest?.sizePhrase ?? "nothing has a date"
            )
            Tile(
                title: "Largest single item",
                figure: recap.largest?.name ?? "Unknown",
                detail: recap.largest?.sizePhrase ?? "nothing has a size"
            )
        }
        .padding(.horizontal, 24)
    }

    private func footer(_ recap: YearInFiles.Recap) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if recap.isPartial {
                Text("Some folders could not be read, so these totals are floors.")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.warning)
            }
            HStack {
                Text("Figures cover what DiskBop was running for.")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkFaint)
                Spacer()
                Button("Save as image…") { save() }
                    .buttonStyle(.bopSoft)
                Button("Done") { dismiss() }
                    .buttonStyle(.bopFilled)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
    }

    private var notEnough: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Not enough history yet")
                .font(.display(15, .semibold))
                .foregroundStyle(Palette.ink)
            Text("DiskBop needs at least two days of history on this disk before it can "
                + "say what changed. Come back tomorrow.")
                .font(.system(size: 12))
                .foregroundStyle(Palette.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.bopFilled)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
    }

    /// Renders the sheet itself to a PNG. Written only where the save panel
    /// says, like everything else that leaves the app.
    @MainActor
    private func save() {
        guard let recap else { return }
        let card = VStack(alignment: .leading, spacing: 0) {
            header
            tiles(recap)
                .padding(.bottom, 24)
        }
        .frame(width: 620)
        .background(Palette.card)

        let renderer = ImageRenderer(content: card)
        renderer.scale = 2
        guard let image = renderer.nsImage,
              let data = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: data),
              let png = bitmap.representation(using: .png, properties: [:]) else { return }

        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(disk.volume.name) this year.png"
        panel.allowedContentTypes = [.png]
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? png.write(to: url)
    }
}

private struct Tile: View {
    let title: String
    let figure: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased())
                .font(.system(size: 9, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(Palette.inkFaint)
            Text(figure)
                .font(.display(18, .bold))
                .foregroundStyle(Palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(detail)
                .font(.system(size: 11))
                .foregroundStyle(Palette.inkSoft)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Palette.surface)
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Palette.cardEdge, lineWidth: 1)
                }
        }
    }
}
