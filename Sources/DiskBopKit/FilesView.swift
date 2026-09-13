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

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Palette.cardEdge)
            if let notice {
                Banner(text: notice)
                Divider().overlay(Palette.cardEdge)
            }
            if !model.sift.nodes.isEmpty, let inventory = disk.inventory {
                SiftView(model: model, disk: disk, inventory: inventory)
            } else {
                body(for: model.tab)
            }
            if !model.review.isEmpty {
                Divider().overlay(Palette.cardEdge)
                reviewBar
            }
        }
        // The file list sits on a plain surface, not the window's gradient:
        // the soft buttons and filter pills are lavender, and lavender on
        // lavender makes a control look like a label.
        .background(Palette.surface)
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
        if let failure = disk.failure { return failure }
        if let banner = disk.mapAgeBanner { return banner }
        switch disk.state {
        case .disconnected:
            return disk.inventory == nil
                ? "This disk is disconnected."
                : "This disk was disconnected. These results are from when it was last connected."
        case .locked:
            return "This disk is locked. Unlock it in Disk Utility to look through it."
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
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                DriveArtwork(shape: .init(disk.volume), width: 64)
                VStack(alignment: .leading, spacing: 3) {
                    Text(disk.volume.name)
                        .font(.display(24, .bold))
                        .foregroundStyle(Palette.ink)
                    Text(summary)
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.inkSoft)
                    if let speedometer = disk.speedometer {
                        Text(speedometer)
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(Palette.accent)
                            .accessibilityLabel("Scan speed: \(speedometer)")
                    }
                    if let provenance = disk.mapSubtitle {
                        Text(provenance)
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.inkFaint)
                    }
                    if let scope = disk.scopeNote {
                        Text(scope)
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.inkFaint)
                    }
                }
                Spacer()
                DiskControls(model: model, disk: disk)
            }
            // Controls for a list that does not exist yet are just furniture.
            if let inventory = disk.inventory {
                HStack(spacing: 12) {
                    Breadcrumbs(model: model, inventory: inventory)
                    TabPicker(
                        model: model,
                        // A map has no history to compare with and no files on
                        // this Mac to read, so it offers neither screen.
                        tabs: disk.isMap
                            ? AppModel.DiskTab.allCases.filter {
                                $0 != .changes && $0 != .duplicates
                            }
                            : AppModel.DiskTab.allCases
                    )
                }
                if model.tab == .files {
                    FilterBar(model: model)
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .background {
            LinearGradient(
                colors: [Palette.windowTop.opacity(0.7), Palette.windowBottom.opacity(0.35)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    /// Two separate figures, labelled separately, because they answer
    /// different questions: what matched the filter, and how much room the
    /// disk has. Selecting files does not change the second one.
    private var summary: String {
        guard disk.inventory != nil else { return "No files checked yet." }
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
        guard let capacity = disk.capacity else { return head }
        guard !disk.isMap else {
            return "\(head) · \(ByteText.short(capacity.available)) free when the map was saved"
        }
        return "\(head) · \(ByteText.short(capacity.available)) available on the disk"
    }

    // MARK: - Content

    /// The three screens a disk has. They share a location, so opening a
    /// folder in one and switching shows that folder in the others.
    @ViewBuilder
    private func body(for tab: AppModel.DiskTab) -> some View {
        switch tab {
        case .files:
            content
        case .changes:
            if let inventory = disk.inventory, !disk.isMap {
                ChangesView(model: model, disk: disk, inventory: inventory)
            } else {
                content
            }
        case .duplicates:
            if let inventory = disk.inventory {
                DuplicatesView(model: model, disk: disk, inventory: inventory)
            } else {
                content
            }
        case .media:
            if let inventory = disk.inventory {
                MediaView(model: model, disk: disk, inventory: inventory)
            } else {
                content
            }
        case .strata:
            if let inventory = disk.inventory {
                StrataView(model: model, inventory: inventory, children: disk.childIndex)
            } else {
                content
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let inventory = disk.inventory {
            if model.results.nodes.isEmpty {
                emptyResults
            } else {
                results(inventory)
            }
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
                    allowanceFor: $allowanceFor
                )
            }
            .onChange(of: model.focusedNode) { _, node in
                guard let node else { return }
                withAnimation(.easeOut(duration: 0.12)) { scroller.scrollTo(node, anchor: .center) }
            }
        }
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
            "DiskBop hasn't been allowed to read this disk",
            detail: "Choose a folder to check. Only what you choose is read, "
                + "and only names, sizes and dates."
        ) {
            Button("Choose a folder…") { model.requestAccess(for: disk, wholeDisk: false) }
                .buttonStyle(.bopFilled)
        }
    }

    private func message(
        _ title: String,
        detail: String,
        @ViewBuilder action: () -> some View = { EmptyView() }
    ) -> some View {
        VStack(spacing: 10) {
            Mascot(size: 76)
            Text(title)
                .font(.display(17, .semibold))
                .foregroundStyle(Palette.ink)
            Text(detail)
                .font(.system(size: 13))
                .foregroundStyle(Palette.inkSoft)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            action()
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }

    // MARK: - Review bar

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
                if model.canOffload(from: disk) {
                    // For photos and videos, "deal with it" usually means "get
                    // it off this Mac", not "throw it away".
                    Button("Move to a disk…") { model.sift.isOffloading = true }
                        .buttonStyle(.bopSoft)
                }
                Button("Review \(model.review.count) item\(model.review.count == 1 ? "" : "s")") {
                    isReviewing = true
                }
                .buttonStyle(.bopFilled)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .background(Palette.surface)
    }
}
