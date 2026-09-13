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
    var onAllow: () -> Void
    /// Bopping the mascot re-reads this disk's capacity. Nothing else on the
    /// card asks the disk a question, so this is the one live control.
    var onBop: (() -> Void)?

    @State private var isHovering = false
    /// "Most of it: Downloads, +20 GiB this week", worked out off the body.
    ///
    /// `AppModel.attribution(for:)` lists a directory and reads up to eight
    /// snapshot files. It was called from inside this card's view builder, so
    /// a card for a filling disk did all of that on every redraw — including
    /// every frame of the pointer moving across it.
    @State private var attribution: WeatherAttribution.Attribution?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 18) {
                ZStack(alignment: .bottomTrailing) {
                    DriveArtwork(
                        shape: .init(disk.volume),
                        isDimmed: !disk.volume.isMounted || disk.isMap
                    )
                    if disk.isMap {
                        Image(systemName: "envelope.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.accent)
                            .padding(4)
                            .background(Circle().fill(Palette.card))
                            .offset(x: 4, y: 2)
                            .accessibilityHidden(true)
                    }
                }
                details
                if let onBop {
                    BopButton(action: onBop)
                        .padding(.top, 2)
                }
            }
            .padding(.bottom, 16)

            if !disk.isMap, disk.volume.isMounted, let capacity = disk.capacity {
                CapacityBar(fraction: capacity.usedFraction)
                    .padding(.bottom, 10)
            }
            if !disk.isMap, let sentence = disk.weatherSentence {
                weather(sentence)
                    .padding(.bottom, 10)
            }
            if let line = Allowances.cardLine(disk.allowanceReadings) {
                allowance(line)
                    .padding(.bottom, 10)
            }

            Divider().overlay(Palette.cardEdge)

            status
                .padding(.top, 14)
        }
        .padding(20)
        // The forecast only moves when a new capacity reading arrives, so that
        // is what this follows. Nothing here touches the filesystem again
        // until it does.
        .task(id: attributionKey) { attribution = model.attribution(for: disk) }
        .background {
            CardBackground()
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

    private var details: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(disk.volume.name)
                .font(.display(19, .bold))
                .foregroundStyle(Palette.ink)
                .lineLimit(1)
            Text(disk.mapSubtitle ?? disk.volume.subtitle)
                .font(.system(size: 13))
                .foregroundStyle(Palette.inkSoft)
            // What the owner wrote about this disk in the Drawer. It is the
            // one thing no amount of scanning can work out, so it travels with
            // the disk when it is plugged back in.
            if !disk.note.isEmpty {
                Text("“\(disk.note)”")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.inkFaint)
                    .lineLimit(2)
            }
            Color.clear.frame(height: 8)

            if let line = disk.mapCapacityLine {
                Text(line)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.inkSoft)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(disk.capacityPhrase)
                    .font(.display(20, .bold))
                    .foregroundStyle(disk.volume.isMounted ? Palette.ink : Palette.inkSoft)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }

            if let capacity = disk.capacity, disk.volume.isMounted, !disk.isMap {
                Text("\(ByteText.short(capacity.total)) total")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.inkFaint)
                if let purgeable = capacity.purgeable {
                    // Shown apart from "available", because macOS would only
                    // free this if something needed the room.
                    Text("\(ByteText.short(purgeable)) more the system could free up")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.inkFaint)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
        "\(disk.weather.band.rawValue)-\(disk.capacity?.readAt.timeIntervalSince1970 ?? 0)"
    }

    // MARK: - Status

    private var status: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    StatusDot(color: dotColor)
                    Text(disk.state.label)
                        .font(.display(13, .medium))
                        .foregroundStyle(Palette.ink)
                }
                if let space = disk.isMap ? nil : disk.spaceFreshness {
                    Text(space)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.inkFaint)
                }
                // Through the model rather than the disk: when the background
                // agent is the one keeping this index current, the card says
                // so, and falls back to the disk's own answer when it is not.
                if let files = disk.isMap ? nil : model.filesFreshness(for: disk) {
                    Text(files)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.inkFaint)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 12)
            action
        }
    }

    private var dotColor: Color {
        switch disk.state {
        case .watching: Palette.live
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
            Button("Unlock in Disk Utility") { openDiskUtility() }
                .buttonStyle(.bopSoft)
        case .disconnected:
            Button("Reconnect to check") {}
                .buttonStyle(.bopQuiet)
                .disabled(true)
        case .needsAccess:
            Button("Choose what to check") { onAllow() }
                .buttonStyle(.bopFilled)
        default:
            Button(disk.inventory == nil ? "Check files" : "See files") { onOpen() }
                .buttonStyle(.bopSoft)
        }
    }

    private func openDiskUtility() {
        NSWorkspace.shared.open(URL(filePath: "/System/Applications/Utilities/Disk Utility.app"))
    }
}
