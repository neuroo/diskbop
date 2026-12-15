//
//  EmptyState.swift
//  DiskBop
//

import SwiftUI

struct EmptyState<Action: View>: View {

    let title: String
    var detail: String?
    var symbol = "folder"
    @ViewBuilder var action: () -> Action

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: symbol)
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(Palette.inkSoft)
                .padding(.bottom, 16)
                .accessibilityHidden(true)
            Text(title)
                .font(.display(19, .semibold))
                .foregroundStyle(Palette.ink)
                .multilineTextAlignment(.center)
            if let detail {
                Text(detail)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.inkSoft)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 400)
                    .padding(.top, 8)
            }
            action()
                .padding(.top, 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }
}

extension EmptyState where Action == EmptyView {
    init(title: String, detail: String? = nil, symbol: String = "folder") {
        self.init(title: title, detail: detail, symbol: symbol) { EmptyView() }
    }
}
