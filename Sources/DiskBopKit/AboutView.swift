//
//  AboutView.swift
//  DiskBop
//

import SwiftUI

struct AboutView: View {

    @Environment(\.openURL) private var openURL
    var version = Bundle.main.shortVersion

    var body: some View {
        VStack(spacing: 14) {
            Mascot(size: 104)
            VStack(spacing: 4) {
                Text("DiskBop")
                    .font(.display(26, .bold))
                    .foregroundStyle(Palette.ink)
                Text("Version \(version)")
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
                point("lock.shield", "Your index stays on this Mac. No account or analytics.")
                point("eye", "Scans use file metadata. Previews, duplicate checks and transfers "
                    + "can read file contents.")
                point("trash", "Moved items stay in the Trash until you empty it.")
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
