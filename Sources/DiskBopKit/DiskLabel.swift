//
//  DiskLabel.swift
//  DiskBop
//

import AppKit
import SwiftUI
import DiskBopCore

/// A paper card for a drive.
///
/// 89 × 51 mm — a business card — so it can be printed, cut out and dropped in
/// the drawer beside the disk. The one piece of DiskBop that leaves the Mac on
/// purpose, and it carries only what the owner already chose to write down
/// plus the five largest folders.
///
/// Saved as a PDF through a save panel, which needs no entitlement. Printing
/// directly would need `com.apple.security.print`, which is a separate
/// decision and not taken here.
enum DiskLabel {

    /// Points, at 72 to the inch: 89 × 51 mm.
    static let size = CGSize(width: 252, height: 144)

    @MainActor
    static func save(for disk: Disk, folders: [(name: String, size: Int64)]) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(disk.volume.name) label.pdf"
        panel.allowedContentTypes = [.pdf]
        panel.message = "A card to keep with the disk."
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let data = pdf(for: disk, folders: folders) else { return }
        try? data.write(to: url)
    }

    /// A4, and Letter for the Macs that are not in Europe. Ten labels, two
    /// across and five down, on whichever the person's own paper is.
    static let sheetSize = CGSize(width: 595, height: 842)
    static let perSheet = 10

    /// One page of labels for the whole drawer, so a drawer of disks can be
    /// labelled in one pass rather than ten.
    @MainActor
    static func saveSheet(for disks: [(disk: Disk, folders: [(name: String, size: Int64)])]) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Disk labels.pdf"
        panel.allowedContentTypes = [.pdf]
        panel.message = "Ten labels to a page. Print, cut out, and drop each one in the drawer."
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let data = sheet(for: disks) else { return }
        try? data.write(to: url)
    }

    @MainActor
    static func sheet(
        for disks: [(disk: Disk, folders: [(name: String, size: Int64)])]
    ) -> Data? {
        let output = NSMutableData()
        guard let consumer = CGDataConsumer(data: output) else { return nil }
        var box = CGRect(origin: .zero, size: sheetSize)
        guard let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }

        for page in stride(from: 0, to: max(disks.count, 1), by: perSheet) {
            let some = Array(disks[page..<min(page + perSheet, disks.count)])
            let renderer = ImageRenderer(content: sheetPage(some))
            renderer.proposedSize = ProposedViewSize(sheetSize)
            renderer.render { _, draw in
                context.beginPDFPage(nil)
                draw(context)
                context.endPDFPage()
            }
        }
        context.closePDF()
        return output as Data
    }

    @MainActor
    static func sheetPage(
        _ disks: [(disk: Disk, folders: [(name: String, size: Int64)])]
    ) -> some View {
        VStack(spacing: 18) {
            ForEach(Array(stride(from: 0, to: disks.count, by: 2)), id: \.self) { row in
                HStack(spacing: 18) {
                    ForEach(row..<min(row + 2, disks.count), id: \.self) { index in
                        card(
                            for: disks[index].disk,
                            folders: disks[index].disk.volume.isEncrypted
                                ? []
                                : Array(disks[index].folders.prefix(5))
                        )
                        .frame(width: size.width, height: size.height)
                        .overlay {
                            // A cutting guide, faint enough not to print as a
                            // frame around the card.
                            Rectangle().strokeBorder(Palette.cardEdge, lineWidth: 0.5)
                                .accessibilityHidden(true)
                        }
                    }
                    if row + 1 >= disks.count { Spacer().frame(width: size.width) }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(28)
        .frame(width: sheetSize.width, height: sheetSize.height, alignment: .top)
        .background(.white)
    }

    @MainActor
    static func pdf(for disk: Disk, folders: [(name: String, size: Int64)]) -> Data? {
        // An encrypted disk's folder names never leave it (rule 6).
        let lines = disk.volume.isEncrypted ? [] : Array(folders.prefix(5))
        let renderer = ImageRenderer(content: card(for: disk, folders: lines))
        renderer.proposedSize = ProposedViewSize(size)

        let output = NSMutableData()
        guard let consumer = CGDataConsumer(data: output) else { return nil }
        var box = CGRect(origin: .zero, size: size)
        guard let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        renderer.render { _, draw in
            context.beginPDFPage(nil)
            draw(context)
            context.endPDFPage()
            context.closePDF()
        }
        return output as Data
    }

    @MainActor
    static func card(for disk: Disk, folders: [(name: String, size: Int64)]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(disk.volume.name)
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .foregroundStyle(.black)
            Text(summary(for: disk))
                .font(.system(size: 8))
                .foregroundStyle(.black.opacity(0.6))

            Spacer(minLength: 4)

            ForEach(folders, id: \.name) { folder in
                HStack(spacing: 4) {
                    Text(folder.name)
                        .font(.system(size: 7))
                        .foregroundStyle(.black.opacity(0.8))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(ByteText.short(folder.size))
                        .font(.system(size: 7))
                        .foregroundStyle(.black.opacity(0.55))
                }
            }
            if disk.volume.isEncrypted {
                Text("Encrypted — no file list is kept.")
                    .font(.system(size: 7))
                    .foregroundStyle(.black.opacity(0.55))
            }

            Spacer(minLength: 4)

            if !disk.note.isEmpty {
                Text("“\(disk.note)”")
                    .font(.system(size: 8, weight: .medium))
                    .foregroundStyle(.black.opacity(0.75))
                    .lineLimit(1)
            }
            Text("DiskBop · \(Date().formatted(date: .abbreviated, time: .omitted))")
                .font(.system(size: 6))
                .foregroundStyle(.black.opacity(0.35))
        }
        .padding(12)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .background(.white)
        .accessibilityElement(children: .combine)
    }

    @MainActor
    private static func summary(for disk: Disk) -> String {
        guard let capacity = disk.capacity else { return "Last seen \(day(disk.lastSeen))" }
        return "\(ByteText.short(capacity.total)) · "
            + "\(ByteText.short(capacity.available)) free on \(day(disk.lastSeen))"
    }

    private static func day(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .omitted)
    }
}
