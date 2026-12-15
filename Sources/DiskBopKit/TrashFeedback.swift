//
//  TrashFeedback.swift
//  DiskBop
//

import SwiftUI

struct TrashFeedback: View {
    let outcome: TrashOutcome
    let close: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: outcome.isCompleteSuccess
                ? "checkmark.circle.fill" : "exclamationmark.triangle")
                .foregroundStyle(outcome.isCompleteSuccess ? Palette.accent : Palette.warning)
            VStack(alignment: .leading, spacing: 3) {
                Text(outcome.headline).font(.display(13, .medium))
                if let failure = outcome.failures.first {
                    Text("\(failure.name) · \(failure.reason)").lineLimit(2)
                        .foregroundStyle(Palette.inkSoft).help(failure.path)
                } else if let path = outcome.moved.first, outcome.moved.count == 1 {
                    Text(path).foregroundStyle(Palette.inkSoft).lineLimit(1)
                        .truncationMode(.middle).help(path)
                }
            }
            Spacer(minLength: 4)
            if !outcome.moved.isEmpty {
                Button("Open Trash", action: TrashService.openTrash).buttonStyle(.bopSoft)
            }
            Button(action: close) {
                Image(systemName: "xmark").frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss").help("Dismiss")
        }
        .font(.system(size: 12))
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
        .background(Palette.surface)
    }
}
