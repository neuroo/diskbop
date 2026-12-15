//
//  MediaPage.swift
//  DiskBop
//

import Foundation
import DiskBopCore

/// Grouping media, counting filters, and naming other copies are CPU work
/// on immutable data. No main-actor observations or file reads are needed.
struct MediaPage: Sendable {
    struct Key: Sendable, Equatable {
        let generation: UInt64
        let scope: Int32
        let changed: Date?
        let revision: UInt64
        let hidden: Bool
    }

    let set: MediaSet
    let events: [MediaEvents.Event]
    let roll: MediaRoll
    let libraries: [LibraryCard.Found]
    let sources: [MediaSources.Source]

    static func load(
        _ input: Key, in inventory: Inventory, children: ChildIndex?, table: MediaTable
    ) async -> Self {
        let index = children ?? ChildIndex(inventory)
        let set = MediaSet.of(
            inventory,
            under: input.scope,
            children: index,
            table: table,
            includeHidden: input.hidden
        )
        var libraries: [LibraryCard.Found] = []
        if index.accounts(for: inventory) {
            for child in index.children(of: input.scope) {
                if Task.isCancelled { break }
                let node = Int(child)
                let flags = inventory.flags(of: node)
                guard flags.contains(.directory), !flags.contains(.removed),
                      input.hidden || !flags.contains(.hidden) else { continue }
                let name = inventory.name(of: node)
                guard let app = LibraryCard.App(fileName: name) else { continue }
                libraries.append(LibraryCard.Found(
                    name: name,
                    size: inventory.allocatedSize[node],
                    app: app
                ))
            }
        }
        return Self(
            set: set,
            events: MediaEvents.of(set, in: inventory, table: table),
            roll: MediaRoll.of(set),
            libraries: libraries,
            sources: MediaSources.of(set, table: table).sources
        )
    }

    func details(
        in index: Inventory, disk: VolumeIdentity, twins: Twins.Index
    ) async -> (counts: [MediaLens: Int], elsewhere: [String: String]) {
        let counts = set.counts(in: index, twins: twins, disk: disk)
        var details: [String: String] = [:]
        for event in events {
            if Task.isCancelled { break }
            details[event.id] = AppModel.elsewhere(event, inventory: index, disk: disk, index: twins)
        }
        return (counts, details)
    }

    static func filter(
        _ query: MediaQuery,
        in index: Inventory,
        set: MediaSet,
        events: [MediaEvents.Event],
        disk: VolumeIdentity,
        twins: Twins.Index? = nil
    ) async -> (results: MediaResults, events: [MediaEvents.Event]) {
        let run = set.run(query, in: index, twins: twins, disk: disk)
        guard query.isNarrowed else { return (run, events) }
        let kept = Set(run.items.map(\.node))
        return (run, events.compactMap { $0.narrowed(to: kept, in: index) })
    }
}
