//
//  AgentWork.swift
//  DiskBopAgentCore
//

import DiskBopCore
import Foundation

/// Runs the scanner somewhere that is not the agent's main thread and not the
/// cooperative pool.
///
/// The same reasoning as `ScanService` in the app, which the agent cannot use
/// because that lives in DiskBopKit and this process links no UI: the scanner
/// blocks, its assembler waits on the workers and the workers wait on the
/// filesystem, so handing that to `Task.detached` would park one of Swift
/// concurrency's few threads for the length of a scan.
enum AgentWork {

    /// The map goes in and comes back out for the same reason it does in the
    /// app: a refresh needs one, and the agent kept throwing it away and
    /// paying to build it again on the next burst of changes. It comes back
    /// `nil` when the refresh renumbered the index.
    static func refresh(
        _ inventory: Inventory,
        children: ChildIndex?,
        dirtyPaths: [String],
        options: ScanOptions,
        token: ScanToken,
        previousCheck: Date? = nil
    ) async -> RefreshedIndex {
        await withCheckedContinuation { continuation in
            run(named: "refresh") {
                var updated = inventory
                var map = children
                let outcome = InventoryRefresh.apply(
                    dirtyPaths: dirtyPaths,
                    to: &updated,
                    children: &map,
                    options: options,
                    token: token,
                    previousCheck: previousCheck
                )
                continuation.resume(
                    returning: RefreshedIndex(inventory: updated, children: map, outcome: outcome)
                )
            }
        }
    }

    static func scan(
        root: URL,
        options: ScanOptions,
        token: ScanToken
    ) async -> Result<ScanResult, ScanFailure> {
        await withCheckedContinuation { continuation in
            run(named: "scan") {
                continuation.resume(
                    returning: Scan.run(root: root, options: options, token: token)
                )
            }
        }
    }

    static func loadIndex(from url: URL) async -> Inventory? {
        await withCheckedContinuation { continuation in
            run(named: "load-index") {
                continuation.resume(returning: try? InventorySnapshot.read(from: url))
            }
        }
    }

    static func saveIndex(_ inventory: Inventory, to url: URL) async -> Bool {
        await withCheckedContinuation { continuation in
            run(named: "save-index") {
                let written = (try? InventorySnapshot.write(inventory, to: url)) != nil
                continuation.resume(returning: written)
            }
        }
    }

    /// Nobody asked for any of this, so all of it runs under everything that
    /// anyone did ask for.
    /// Everything the agent does runs at background priority: it works when
    /// nobody asked it to, so it must never compete with the person using the
    /// Mac.
    private static func run(named name: String, _ body: @escaping @Sendable () -> Void) {
        ScanThread.start(name, quality: .background, body)
    }
}
