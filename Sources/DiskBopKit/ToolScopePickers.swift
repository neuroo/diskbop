//
//  ToolScopePickers.swift
//  DiskBopKit
//

import SwiftUI
import DiskBopCore

struct ToolScopePickers: View {
    let report: ToolStorage.Report
    @Binding var filter: ToolFileSearch

    private var kinds: [ToolStorage.Kind] {
        let tool = report.tools.first { $0.name == filter.owner }
        return ToolStorage.Kind.allCases.filter { kind in
            if let tool { return tool.counts[kind] != nil }
            return report.tools.contains { $0.counts[kind] != nil }
        }
    }

    var body: some View {
        Menu(filter.owner ?? "All tools") {
            Button("All tools") { filter.owner = nil }
            Divider()
            ForEach(report.tools) { tool in
                Button(tool.name) {
                    filter.owner = tool.name
                    if let kind = filter.kind, tool.counts[kind] == nil { filter.kind = nil }
                }
            }
        }
        .accessibilityLabel("Tool")
        .frame(maxWidth: 140, alignment: .leading)
        Menu(filter.kind?.rawValue ?? "All data") {
            Button("All data") { filter.kind = nil }
            Divider()
            ForEach(kinds, id: \.self) { kind in
                Button(kind.rawValue) { filter.kind = kind }
            }
        }
        .accessibilityLabel("Data type")
        .frame(maxWidth: 178, alignment: .leading)
    }
}
