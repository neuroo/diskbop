//
//  AboutView.swift
//  DiskBop
//

import SwiftUI

struct AboutView: View {

    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 14) {
            Mascot(size: 104)
            VStack(spacing: 4) {
                Text("DiskBop")
                    .font(.display(26, .bold))
                    .foregroundStyle(Palette.ink)
                Text("Version \(Bundle.main.shortVersion)")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.inkFaint)
            }

            Text("Keep an eye on your disks. See what takes up space. "
                + "Review what can go.")
                .font(.system(size: 13))
                .foregroundStyle(Palette.inkSoft)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)

            VStack(alignment: .leading, spacing: 8) {
                point("lock.shield", "Nothing leaves your Mac. DiskBop has no network code at all.")
                point("eye", "Reads names, sizes and dates. Never the contents of your files.")
                point("trash", "Moves items to the Trash, where you can put them back. "
                    + "It never deletes anything outright.")
            }
            .padding(14)
            .background { CardBackground(radius: 12) }

            Button("Open the source") {
                openURL(DiskBopApp.repositoryURL)
            }
            .buttonStyle(.bopSoft)

            Text("MIT licensed. © 2026 Romain Gaucher.")
                .font(.system(size: 11))
                .foregroundStyle(Palette.inkFaint)
        }
        .padding(28)
        .frame(width: 400)
        .background { WindowBackground() }
    }

    private func point(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(Palette.accent)
                .frame(width: 18)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(Palette.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}
