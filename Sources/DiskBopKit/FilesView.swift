//
//  FilesView.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

/// One disk's files, filtered.
struct FilesView: View {

    @Bindable var model: AppModel
    let disk: Disk
    @State private var isReviewing = false
    /// The folder an allowance is being set for, by path.
    @State private var allowanceFor: String?
    /// The app somebody asked what else belongs to.
    @State private var leftoversFor: LeftoverScan.App?

    var body: some View {
        VStack(spacing: 0) {
            if model.tab == .tools {
                ToolHeader(model: model, disk: disk)
            } else {
                header
            }
            Divider().overlay(Palette.cardEdge)
            if let notice {
                Banner(text: notice)
                Divider().overlay(Palette.cardEdge)
            }
            // Coverage describes the results still on screen during a rescan.
            if !disk.isMap, let index = disk.inventory,
               disk.stoppedAtEntryLimit || !index.isCompletelyCovered {
                CoverageBar(model: model, disk: disk)
                Divider().overlay(Palette.cardEdge)
            }
            if !model.sift.nodes.isEmpty, let inventory = disk.inventory {
                SiftView(model: model, disk: disk, revision: inventory.revision)
            } else {
                body(for: model.tab)
            }
            if !isReviewing, let outcome = model.lastOutcome {
                Divider().overlay(Palette.cardEdge)
                TrashFeedback(outcome: outcome) { model.lastOutcome = nil }
            }
            if !model.review.isEmpty {
                Divider().overlay(Palette.cardEdge)
                reviewBar
            }
        }
        .background(Palette.surface)
        .onChange(of: disk.scopeID) {
            allowanceFor = nil
            leftoversFor = nil
        }
        .sheet(item: $leftoversFor) { app in
            LeftoverSheet(
                model: model,
                disk: disk,
                app: app,
                isShowing: Binding(get: { true }, set: { if !$0 { leftoversFor = nil } })
            )
        }
        .modifier(DiskSheets(
            model: model,
            disk: disk,
            isReviewing: $isReviewing,
            allowanceFor: $allowanceFor
        ))
    }

    /// What is true about this disk right now that the list below cannot say
    /// for itself. Results are kept and stay visible; what changes is that
    /// they are labelled as what they are.
    private var notice: String? {
        if model.tab == .files, let issue = model.queryIssue { return issue }
        if disk.waitingForMemory {
            return "File updates are on hold while your Mac is low on memory."
        }
        if let failure = disk.failure { return failure }
        if let banner = disk.mapAgeBanner { return banner }
        switch disk.state {
        case .disconnected:
            return disk.inventory == nil
                ? "This disk is disconnected."
                : "This disk was disconnected. These results are from when it was last connected."
        case .locked:
            return nil
        case .map:
            return nil
        case .paused where disk.inventory != nil:
            return "File updates are paused. These results are from the last check."
        default:
            return nil
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Text(disk.volume.name).font(.display(18)).foregroundStyle(Palette.ink).lineLimit(1)
                if disk.volume.isMounted, !disk.isMap, disk.inventory != nil, !disk.hasDiskAccess {
                    Button("Explore disk…") { model.requestAccess(for: disk, wholeDisk: true) }
                        .buttonStyle(.link)
                        .help("Choose the disk itself to include folders outside the current scan")
                        .disabled(model.isTrashing || model.offloadRun != nil || disk.isEjecting)
                }
                if let capacity = disk.capacity {
                    let free = ByteText.short(capacity.available)
                    Text(disk.isMap ? "\(free) free when saved" :
                            disk.volume.isMounted ? "\(free) free" : "\(free) free at last check")
                        .foregroundStyle(Palette.inkSoft)
                }
                Spacer(minLength: 0)
                if disk.state != .locked {
                    DiskControls(model: model, disk: disk).fixedSize()
                }
            }
            if model.query.scope != 0 || disk.inventory == nil, let note = statusLine {
                Text(note).font(.system(size: 12)).foregroundStyle(Palette.inkSoft)
            }
            // Controls for a list that does not exist yet are just furniture.
            if disk.state != .locked, let inventory = disk.inventory {
                HStack(spacing: 12) {
                    if model.query.scope == 0 {
                        if let note = statusLine {
                            Text(note).font(.system(size: 12)).foregroundStyle(Palette.inkSoft)
                        }
                        Spacer(minLength: 0)
                    } else {
                        Breadcrumbs(model: model, inventory: inventory)
                    }
                    TabPicker(
                        model: model,
                        // A map has no history to compare with and no files on
                        // this Mac to read, so it offers neither screen.
                        tabs: disk.isMap
                            ? AppModel.DiskTab.allCases.filter {
                                $0 != .changes && $0 != .duplicates && $0 != .tools
                            }
                            : AppModel.DiskTab.allCases
                    )
                }
                if model.tab == .files {
                    FilterBar(model: model)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Palette.surface)
    }

    private var statusLine: String? {
        let indexed = model.tab == .space && model.query.scope == 0 ? disk.inventory.flatMap {
            $0.isEmpty ? nil : "\(ByteText.short($0.allocatedSize[0])) indexed"
        } : nil
        let scope = disk.stoppedAtEntryLimit || disk.inventory?.isCompletelyCovered == false
            ? disk.scopeLabel : disk.scopeNote
        let details = [disk.mapSubtitle, scope, indexed, disk.speedometer,
                       model.tab == .files ? summary : nil].compactMap { $0 }
        return details.isEmpty ? nil : details.joined(separator: "  ·  ")
    }

    /// Two separate figures, labelled separately, because they answer
    /// different questions: what matched the filter, and how much room the
    /// disk has. Selecting files does not change the second one.
    private var summary: String {
        guard disk.inventory != nil else { return "No files checked yet." }
        if model.isQuerying { return "Searching the index…" }
        let count = model.results.matchCount
        let size = ByteText.short(model.results.matchedAllocated)
        // Browsing and searching are answering different questions, and saying
        // "3 files match" about the contents of a folder would be a strange
        // way to describe a folder.
        let head: String
        if model.query.isSearching {
            head = count == 1
                ? "1 file matches, \(size) of file data"
                : "\(count.formatted()) files match, \(size) of file data"
        } else {
            head = "\(Count.items(count)), \(size)"
        }
        return head
    }

    // MARK: - Content

    /// The screens a disk has. They share a location, so opening a folder in
    /// one and switching shows that folder in the others.
    @ViewBuilder
    private func body(for tab: AppModel.DiskTab) -> some View {
        // The index is what every screen but Files needs, so it is asked for
        // once here rather than in seven branches.
        if disk.state == .locked {
            EmptyState(
                title: "\(disk.volume.name) is locked",
                detail: "Select the disk in Disk Utility and choose Mount. Enter your password there. "
                    + "DiskBop will update when the disk is available.",
                symbol: "lock"
            ) {
                Button("Open Disk Utility") { openDiskUtility() }.buttonStyle(.bopFilled)
            }
        } else if tab == .tools, disk.inventory == nil {
            ToolSetupView(model: model, disk: disk)
        } else if let inventory = disk.inventory {
            screen(tab, inventory)
        } else {
            content
        }
    }

    @ViewBuilder
    private func screen(_ tab: AppModel.DiskTab, _ inventory: Inventory) -> some View {
        switch tab {
        case .space:
            SpaceView(model: model, disk: disk, inventory: inventory).id(disk.scopeID)
        case .map:
            MapView(model: model, disk: disk, revision: inventory.revision)
        case .files:
            content
        case .changes:
            if disk.isMap {
                content
            } else {
                ChangesView(model: model, disk: disk, inventory: inventory)
            }
        case .tools:
            ToolStorageView(model: model, disk: disk)
                .id(disk.identity)
        case .duplicates:
            DuplicatesView(model: model, disk: disk, inventory: inventory)
        case .media:
            MediaView(model: model, disk: disk, inventory: inventory)
        case .strata:
            StrataView(model: model, disk: disk, revision: inventory.revision)
        }
    }

    @ViewBuilder
    private var content: some View {
        if let inventory = disk.inventory {
            if model.isQuerying {
                ProgressView("Searching the index…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.results.nodes.isEmpty {
                emptyResults
            } else {
                results(inventory)
            }
        } else if disk.state == .disconnected {
            message("Reconnect this disk", detail: "Connect it to your Mac to check its files.")
        } else if disk.state.isBusy {
            message("Checking files…", detail: disk.filesFreshness ?? "")
        } else if disk.accessURL == nil {
            notAllowed
        } else {
            message(
                "Nothing checked yet",
                detail: "DiskBop will read the names, sizes and dates of the files here."
            ) {
                Button("Check files now") { Task { await model.scan(disk) } }
                    .buttonStyle(.bopFilled)
            }
        }
    }

    private func results(_ inventory: Inventory) -> some View {
        ScrollViewReader { scroller in
            ScrollView {
                FileList(
                    model: model,
                    disk: disk,
                    inventory: inventory,
                    largest: largestShown,
                    allowanceFor: $allowanceFor,
                    leftoversFor: $leftoversFor
                )
            }
            .onChange(of: model.query.scope) { scroller.scrollTo(0, anchor: .top) }
            .onChange(of: model.focusedNode) { _, node in
                guard let node, let position = model.results.nodes.firstIndex(of: node) else { return }
                withAnimation(.easeOut(duration: 0.12)) { scroller.scrollTo(position, anchor: .center) }
            }
        }
        .id(model.queryPage)
        // Arrow keys move, Return goes in, Backspace moves to the Trash — the
        // same keys the Finder uses, because someone exploring a disk should
        // not have to learn a second set.
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.upArrow) { model.moveFocus(by: -1); return .handled }
        .onKeyPress(.downArrow) { model.moveFocus(by: 1); return .handled }
        .onKeyPress(.rightArrow) { model.openFocused(); return .handled }
        .onKeyPress(.leftArrow) { model.goUp(); return .handled }
        .onKeyPress(.return) { model.openFocused(); return .handled }
        .onKeyPress(.space) { model.toggleFocusedInReview(); return .handled }
        .onKeyPress(.delete) { model.trashFocused(); return .handled }
    }

    private var largestShown: Int64 {
        guard let inventory = disk.inventory, let first = model.results.nodes.first else { return 1 }
        guard Int(first) < inventory.count else { return 1 }
        if model.query.sort == .oldestFirst {
            return model.results.nodes.reduce(1) { max($0, inventory.allocatedSize[Int($1)]) }
        }
        return max(inventory.allocatedSize[Int(first)], 1)
    }

    private var emptyResults: some View {
        message(
            model.query.isSearching ? "No files match" : "This folder is empty",
            detail: model.query.isSearching
                ? "Try a smaller minimum size, or a longer time span."
                : "There is nothing in here to take up space."
        ) {
            if model.query.isFiltering {
                Button("Clear filters") {
                    model.query = FileQuery()
                    model.runQuery()
                }
                .buttonStyle(.bopSoft)
            }
        }
    }

    private var notAllowed: some View {
        message(
            "Explore \(disk.volume.name)",
            detail: "Select the disk in the macOS dialog, or choose a folder for a smaller scan."
        ) {
            HStack(spacing: 10) {
                Button("Explore disk…") { model.requestAccess(for: disk, wholeDisk: true) }
                    .buttonStyle(.bopFilled)
                Button("Choose folder…") { model.requestAccess(for: disk, wholeDisk: false) }
                    .buttonStyle(.bopSoft)
            }
        }
    }

    private func message(
        _ title: String,
        detail: String,
        @ViewBuilder action: @escaping () -> some View = { EmptyView() }
    ) -> some View {
        EmptyState(title: title, detail: detail, action: action)
    }
}

// MARK: - Review bar

extension FilesView {
    private var reviewBar: some View {
        HStack(spacing: 12) {
            Text("\(model.review.count) chosen")
                .font(.display(13, .semibold))
                .foregroundStyle(Palette.ink)
            Text(ByteText.short(model.review.totalAllocated))
                .font(.system(size: 13))
                .foregroundStyle(Palette.inkSoft)
            Spacer()
            Button("Clear") { model.review.clear() }
                .buttonStyle(.bopQuiet)
            if let envelope = disk.mapEnvelope {
                // Nothing on a map can be moved, so the one thing to do with a
                // list of it is send it back to whoever the disk belongs to.
                Button("Save a list for \(envelope.from)…") {
                    DiskMapService.saveFlagged(
                        model.review.chosen,
                        mapName: disk.volume.name,
                        from: model.thisMacName
                    )
                }
                .buttonStyle(.bopFilled)
            } else {
                if model.tab != .tools, model.canOffload(from: disk) {
                    // For photos and videos, "deal with it" usually means "get
                    // it off this Mac", not "throw it away".
                    Button("Move to a disk…") { model.sift.isOffloading = true }
                        .buttonStyle(.bopSoft)
                }
                Button("Review \(model.review.count) item\(model.review.count == 1 ? "" : "s")") {
                    model.lastOutcome = nil
                    isReviewing = true
                }
                .buttonStyle(.bopFilled)
                .disabled(!disk.allowsFileChanges)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .background(Palette.surface)
    }
}
