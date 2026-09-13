//
//  Bop.swift
//  DiskBop
//

import SwiftUI

extension Mascot {

    /// The three moods the app can be in.
    ///
    /// Defined now so the artwork can be dropped in later: each face is a
    /// separate picture in the library's bundle, and until those exist the
    /// mascot has one face and nothing breaks. A face changes on an event —
    /// a scan starting, a forecast turning — and never animates between
    /// states, because a mascot that keeps moving is a mascot you end up
    /// hiding.
    enum Face: String, Sendable {
        /// Nothing is being read and nothing has grown lately.
        case resting = "Mascot"
        /// A scan is running.
        case alert = "Mascot-alert"
        /// A disk is filling fast.
        case concerned = "Mascot-concerned"
    }
}

/// The mascot, clickable.
///
/// Bopping it re-reads capacity — the one question that is cheap enough to ask
/// on a whim. The tilt is a transform of the existing picture and not a
/// redrawing of it, it runs once for 400 ms, and Reduce Motion removes it.
struct BopButton: View {

    var size: CGFloat = 44
    var face: Mascot.Face = .resting
    var action: () -> Void

    @State private var isTilted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            bop()
        } label: {
            Mascot(size: size, face: face)
                .rotationEffect(.degrees(isTilted ? -12 : 0), anchor: .bottom)
        }
        .buttonStyle(.plain)
        .help("Bop to check space.")
        .accessibilityLabel("Check space now")
    }

    private func bop() {
        action()
        guard !reduceMotion else { return }
        withAnimation(.spring(duration: 0.18)) { isTilted = true }
        // One tilt and back. Nothing here repeats, and nothing is scheduled
        // while the mascot is sitting still.
        Task {
            try? await Task.sleep(for: .milliseconds(200))
            withAnimation(.spring(duration: 0.2)) { isTilted = false }
        }
    }
}
