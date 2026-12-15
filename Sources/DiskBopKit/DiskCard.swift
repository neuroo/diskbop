//
//  DiskCard.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

/// One disk on the overview.
///
/// The card says four things and no more: what the disk is, how much room is
/// left, how fresh each of those two answers is, and the one action that makes
/// sense right now. There is no score, no colour-coded verdict and no advice —
/// a disk being nearly full is information, and what to do about it is the
/// owner's decision.
struct DiskCard: View {

    let model: AppModel
    let disk: Disk
    /// Where the keyboard is. The card is a way into the disk whether or not
    /// it is focused; this only says so.
    var isFocused = false
    var onOpen: () -> Void
    @State private var isHovering = false
    /// "Most of it: Downloads, +20 GiB this week", worked out off the body.
    ///
    /// `AppModel.attribution(for:)` lists a directory and reads up to eight
    /// snapshot files. It was called from inside this card's view builder, so
    /// a card for a filling disk did all of that on every redraw — including
    /// every frame of the pointer moving across it.
    @State private var attribution: WeatherAttribution.Attribution?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 14) {
                DriveArtwork(shape: .init(disk.volume), isDimmed: !disk.volume.isMounted, width: 30)
                VStack(alignment: .leading, spacing: 4) {
                    Text(disk.volume.name).font(.display(14)).foregroundStyle(Palette.ink)
                        .lineLimit(1).help(disk.volume.name)
                    Text(disk.mapSubtitle ?? disk.volume.subtitle)
                        .font(.system(size: 12)).foregroundStyle(Palette.inkSoft)
                        .lineLimit(2)
                }
                .frame(minWidth: 118, idealWidth: 142, maxWidth: 158, alignment: .leading)
                capacity
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        StatusDot(color: dotColor)
                        Text(disk.volume.isTemporaryImage ? "Mounted" : disk.state.label)
                            .font(.display(12, .medium))
                    }
                    if disk.volume.isTemporaryImage {
                        Text("Until ejected").font(.system(size: 12)).foregroundStyle(Palette.inkSoft)
                    } else if disk.state == .needsAccess || disk.state == .capacityOnly {
                        Button(disk.isWatching ? "Stop watching" : "Watch free space") {
                            model.setWatching(!disk.isWatching, for: disk)
                        }
                        .buttonStyle(.link).font(.system(size: 12))
                        .help("Track available space without scanning files.")
                    } else if !disk.isMap, disk.volume.isMounted,
                              let files = model.filesFreshness(for: disk) {
                        Text(files).font(.system(size: 11)).foregroundStyle(Palette.inkSoft)
                    }
                }
                .frame(width: 136, alignment: .leading)
                action.frame(width: 122, alignment: .trailing)
                EjectButton(model: model, disk: disk)
            }
            if !disk.note.isEmpty {
                Text(disk.note).font(.system(size: 12)).foregroundStyle(Palette.inkSoft)
                    .padding(.leading, 44).lineLimit(2)
            }
            if !disk.isMap, let sentence = disk.weatherSentence {
                weather(sentence).padding(.leading, 44)
            }
            if let line = Allowances.cardLine(disk.allowanceReadings) {
                allowance(line).padding(.leading, 44)
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 6)
        .overlay(alignment: .bottom) { Divider() }
        // The forecast only moves when a new capacity reading arrives, so that
        // is what this follows. Nothing here touches the filesystem again
        // until it does.
        .task(id: attributionKey) {
            let value = await model.attribution(for: disk)
            if !Task.isCancelled { attribution = value }
        }
        .background {
            CardHighlight(isHovering: isHovering, isFocused: isFocused)
        }
        .onHover { isHovering = $0 }
        .contentShape(RoundedRectangle(cornerRadius: CardLayout.radius, style: .continuous))
        // The whole card is the way in. The button in its corner is the same
        // way in, said out loud, and it keeps the click that lands on it.
        .onTapGesture { onOpen() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(spokenLabel)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onOpen() }
    }

    /// What the card is, in the order somebody would want to hear it. The same
    /// three things it shows: which disk, what DiskBop is doing about it, and
    /// how much room is left.
    private var spokenLabel: String {
        [disk.volume.name, disk.state.label, disk.mapCapacityLine ?? disk.capacityPhrase]
            .joined(separator: ", ")
    }

    // MARK: - Details

    private var capacity: some View {
        VStack(alignment: .leading, spacing: 5) {
            if !disk.isMap, disk.volume.isMounted, let reading = disk.capacity {
                let low = reading.isLow && !disk.volume.isTemporaryImage
                Text("\(ByteText.short(reading.available)) free of \(ByteText.short(reading.total))")
                    .font(.display(13, .medium))
                    .monospacedDigit()
                CapacityBar(
                    fraction: reading.usedFraction,
                    height: 5,
                    tint: low ? Palette.warning : Palette.accent.opacity(0.78)
                )
                    .accessibilityLabel("Used space")
                    .accessibilityValue(
                        reading.usedFraction.formatted(.percent.precision(.fractionLength(0)))
                    )
                if let freshness = disk.spaceFreshness {
                    Text(low ? "Low space · \(freshness)" : freshness)
                        .font(.system(size: 11))
                        .foregroundStyle(low ? Palette.warning : Palette.inkFaint)
                }
            } else {
                Text(disk.mapCapacityLine ?? disk.capacityPhrase).foregroundStyle(Palette.inkSoft)
                if !disk.isMap, !disk.volume.isMounted, let freshness = disk.spaceFreshness {
                    Text(freshness).font(.system(size: 11)).foregroundStyle(Palette.inkFaint)
                }
            }
        }
        .frame(minWidth: 150, maxWidth: .infinity, alignment: .leading)
        .help(purgeableHint)
    }

    private var purgeableHint: String {
        guard disk.volume.isMounted, !disk.isMap, let bytes = disk.capacity?.purgeable else {
            return disk.mapCapacityLine ?? disk.capacityPhrase
        }
        return "macOS could free up another \(ByteText.short(bytes)) if needed."
    }

    /// The largest overage, in words. An allowance is a number you asked to
    /// be told about, so it is stated and nothing is suggested.
    private func allowance(_ line: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: "gauge.with.needle")
                .font(.system(size: 12))
                .foregroundStyle(Palette.warning)
                .accessibilityHidden(true)
            Text(line)
                .font(.system(size: 12))
                .foregroundStyle(Palette.warning)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    /// One line, in words, with the symbol carrying no meaning on its own —
    /// and a second saying what is doing the filling, when one folder is.
    private func weather(_ sentence: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                if let symbol = disk.weather.band.symbolName {
                    Image(systemName: symbol)
                        .font(.system(size: 12))
                        .foregroundStyle(
                            disk.weather.band == .fillingFast ? Palette.warning : Palette.inkFaint
                        )
                        .accessibilityLabel(disk.weather.band.title)
                }
                Text(sentence)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            if let attribution {
                Text(attribution.sentence)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkFaint)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(attribution.path ?? attribution.name ?? "")
            }
        }
    }

    /// What the attribution depends on: which way the disk is going, and the
    /// reading that said so.
    private var attributionKey: String {
        "\(disk.volume.isMounted)-\(disk.weather.band.rawValue)-"
            + "\(disk.capacity?.readAt.timeIntervalSince1970 ?? 0)"
    }

    // MARK: - Status

    private var dotColor: Color {
        switch disk.state {
        case .watching, .capacityOnly: Palette.live
        case .updating: Palette.accent
        case .needsAccess: Palette.warning
        default: Palette.resting
        }
    }

    @ViewBuilder
    private var action: some View {
        switch disk.state {
        case .map:
            Button("Look through") { onOpen() }
                .buttonStyle(.bopSoft)
        case .locked:
            // Unlocking is macOS's job. DiskBop never asks for a disk
            // password, in this window or anywhere else.
            Button("Open Disk Utility") { openDiskUtility() }
                .buttonStyle(.bopSoft)
        case .disconnected:
            Button(disk.inventory == nil ? "Details" : "Last scan") { onOpen() }
                .buttonStyle(.bopQuiet)
        case .needsAccess, .capacityOnly:
            Button("Explore disk…") { onOpen() }
                .buttonStyle(.bopSoft)
                .help("Choose the disk or a folder in the macOS access dialog")
        case .updating:
            Button("Progress") { onOpen() }.buttonStyle(.bopSoft)
        default:
            Button(disk.hasDiskAccess ? "Explore" : "Explore disk…") { onOpen() }
                .buttonStyle(.bopSoft)
        }
    }
}

@MainActor
func openDiskUtility() {
    NSWorkspace.shared.open(URL(filePath: "/System/Applications/Utilities/Disk Utility.app"))
}
