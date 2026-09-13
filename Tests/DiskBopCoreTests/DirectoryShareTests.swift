//
//  DirectoryShareTests.swift
//  DiskBopCoreTests
//
//  What fraction of a real tree is directories, which is what decides whether
//  a directory-only snapshot is cheap enough to take every day.
//
//      DISKBOP_BENCHMARK=1 DISKBOP_BENCH_PATH=~/ swift test -c release --filter DirectoryShare
//

import Foundation
import Testing
@testable import DiskBopCore

@Suite("Directory share")
struct DirectoryShareTests {

    static let isEnabled = ProcessInfo.processInfo.environment["DISKBOP_BENCHMARK"] != nil

    @Test("how much of a tree is folders", .enabled(if: isEnabled))
    func measureDirectoryShare() throws {
        let path = ProcessInfo.processInfo.environment["DISKBOP_BENCH_PATH"] ?? NSHomeDirectory()
        let result = try DirectoryScanner.scan(root: URL(filePath: path)).get()
        let inventory = result.inventory

        var directories = 0
        var nameBytes = 0
        for node in 0..<inventory.count where inventory.isDirectory(node) {
            directories += 1
            nameBytes += Int(inventory.nameLength[node])
        }
        let share = Double(directories) / Double(max(inventory.count, 1)) * 100
        // What a snapshot of the rolled-up columns would need per directory:
        // identity, parent, total, and the name.
        let perDirectory = 8.0 + 4 + 8 + Double(nameBytes) / Double(max(directories, 1))
        print(String(
            format: "\n  %@: %d entries, %d folders (%.1f%%), ~%.0f B each -> %.1f MB a snapshot",
            path as NSString,
            inventory.count,
            directories,
            share,
            perDirectory,
            Double(directories) * perDirectory / 1_048_576
        ))
        #expect(directories > 0)
    }
}
