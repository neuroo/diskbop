//
//  Timeline.swift
//  DiskBop
//

import SwiftUI

/// What is happening on this disk in the last ten minutes.
///
/// Almost always absent, which is the point: it appears when something under
/// the current location moved more than 100 MiB, and the rest of the time
/// there is nothing here and nothing running to work that out.
struct RightNowStrip: View {

    let model: AppModel
    let disk: Disk

    var body: some View {
        if let sentence = model.rightNow(for: disk) {
            HStack(spacing: 8) {
                Image(systemName: "waveform")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.live)
                    .accessibilityHidden(true)
                Text(sentence)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.ink)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 9)
            .background(Palette.live.opacity(0.10))
            .accessibilityElement(children: .combine)
        }
    }
}

/// The retained days, as ticks, ending at Now.
///
/// One tick is the comparison point. Play walks from the oldest to Now at four
/// ticks a second and stops there — it never loops, because an animation that
/// runs forever is an animation you end up hiding, and because nothing in this
/// app should keep the CPU busy once it has said what it has to say.
struct TimelineStrip: View {

    let model: AppModel
    let disk: Disk
    let days: [Date]
    let pins: Int

    @State private var isPlaying = false
    @State private var player: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Twenty-three plus Now: as many as fit without the ticks becoming a
    /// texture instead of a control.
    private var ticks: [Date] { Array(days.prefix(23).reversed()) }

    private var selection: Date? { model.comparisonDay ?? days.first }

    var body: some View {
        HStack(spacing: 10) {
            playButton
            strip
            pinButton
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 10)
        .onDisappear { stop() }
        .onKeyPress(.space) { toggle(); return .handled }
        .onKeyPress(.escape) { stop(); return .handled }
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
    }

    private var playButton: some View {
        Button {
            toggle()
        } label: {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 11))
                .frame(width: 22, height: 22)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Palette.accent)
        .background { Circle().fill(Palette.accentSoft) }
        .help("Play the timeline")
        .accessibilityLabel("Play the timeline")
        .accessibilityValue(isPlaying ? "playing" : "stopped")
        .disabled(ticks.count < 2)
    }

    private var strip: some View {
        HStack(spacing: 4) {
            ForEach(Array(ticks.enumerated()), id: \.element) { index, day in
                tick(day, isOn: selection == day, position: index + 1)
            }
            Text("Now")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.inkSoft)
                .padding(.leading, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Timeline")
        .accessibilityValue(valueText)
    }

    private func tick(_ day: Date, isOn: Bool, position: Int) -> some View {
        Button {
            model.comparisonDay = day
        } label: {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(isOn ? Palette.accent : Palette.inkFaint.opacity(0.45))
                .frame(width: isOn ? 5 : 3, height: isOn ? 20 : 13)
        }
        .buttonStyle(.plain)
        .help(day.formatted(date: .abbreviated, time: .omitted))
        .accessibilityLabel(
            "\(day.formatted(date: .abbreviated, time: .omitted)), "
                + "\(position) of \(ticks.count)"
        )
    }

    private var valueText: String {
        guard let selection, let index = ticks.firstIndex(of: selection) else {
            return "Now"
        }
        return "\(selection.formatted(date: .long, time: .omitted)), "
            + "\(index + 1) of \(ticks.count)"
    }

    private var pinButton: some View {
        Button("Pin this day") { model.isPinning = true }
            .buttonStyle(.bopQuiet)
            .disabled(disk.volume.isEncrypted || pins >= HistoryStore.maximumPins)
            .help("Keeps today's history, under a name you choose.")
    }

    // MARK: - Playing

    private func toggle() {
        if isPlaying { stop() } else { play() }
    }

    private func play() {
        guard ticks.count > 1 else { return }
        stop()
        isPlaying = true
        player = Task { @MainActor in
            for day in ticks {
                guard !Task.isCancelled else { return }
                model.comparisonDay = day
                // Four a second, so the whole run is under six seconds. Reduce
                // Motion turns this into stepping, which the same loop does
                // by simply not animating anything.
                try? await Task.sleep(for: .milliseconds(reduceMotion ? 400 : 250))
            }
            // It stops at Now and nothing wakes up afterwards.
            isPlaying = false
            player = nil
        }
    }

    private func stop() {
        player?.cancel()
        player = nil
        isPlaying = false
    }

    private func step(_ offset: Int) {
        stop()
        guard !ticks.isEmpty else { return }
        guard let selection, let index = ticks.firstIndex(of: selection) else {
            model.comparisonDay = ticks.last
            return
        }
        let next = index + offset
        guard ticks.indices.contains(next) else { return }
        model.comparisonDay = ticks[next]
    }
}

/// Naming a day worth keeping.
struct PinSheet: View {

    let model: AppModel
    let disk: Disk

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var saving = false
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Pin today")
                .font(.display(16, .semibold))
                .foregroundStyle(Palette.ink)
            Text("DiskBop writes today's history now and keeps it, whatever else it "
                + "clears out. Name it something you will recognise.")
                .font(.system(size: 12))
                .foregroundStyle(Palette.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
            if failed {
                Text("Couldn’t save today’s snapshot. Check the disk and try again.")
                    .foregroundStyle(Palette.warning)
            }
            TextField("Before…", text: $name)
                .textFieldStyle(.roundedBorder)
                .onChange(of: name) { _, new in
                    if new.count > 40 { name = String(new.prefix(40)) }
                }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.bopQuiet)
                    .keyboardShortcut(.cancelAction)
                Button("Pin this day") {
                    saving = true
                    Task {
                        if await model.pinToday(named: name.isEmpty ? "Pinned" : name, on: disk) {
                            dismiss()
                        } else {
                            failed = true
                        }
                        saving = false
                    }
                }
                .disabled(saving)
                .buttonStyle(.bopFilled)
            }
        }
        .padding(24)
        .frame(width: 420)
        .background(Palette.card)
    }
}

/// Choosing a day from all of them, when the relative names are not enough.
///
/// The menu offers yesterday, a week, a month and the pins, which is what
/// people ask for; this is for the day somebody actually remembers.
struct DayPicker: View {

    let days: [Date]
    var onPick: (Date) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Compare with a day")
                .font(.display(16, .semibold))
                .foregroundStyle(Palette.ink)
            Text("Every day DiskBop still has a record of.")
                .font(.system(size: 12))
                .foregroundStyle(Palette.inkSoft)

            ScrollView {
                VStack(spacing: 0) {
                    ForEach(days, id: \.self) { day in
                        Button {
                            onPick(day)
                            dismiss()
                        } label: {
                            HStack {
                                Text(day.formatted(date: .complete, time: .omitted))
                                    .font(.system(size: 12))
                                    .foregroundStyle(Palette.ink)
                                Spacer()
                            }
                            .padding(.vertical, 7)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Divider().overlay(Palette.cardEdge.opacity(0.6))
                    }
                }
            }
            .frame(maxHeight: 260)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.bopQuiet)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 380)
        .background(Palette.card)
    }
}
