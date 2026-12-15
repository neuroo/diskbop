//
//  DiskGrid.swift
//  DiskBop
//

import SwiftUI
import DiskBopCore

/// The grid of disk cards, and the keyboard's way around it.
///
/// Your disks and The Drawer lay their cards out the same way, so the arrows
/// behave the same on both and there is one place to fix if they ever stop.
/// The grid is the focusable stop rather than each card, which is how the file
/// list, Sift and the Strata screen already work: one Tab lands in the cards
/// and the arrows move between them.
struct DiskGrid<Card: View>: View {

    let model: AppModel
    let disks: [Disk]
    var singleColumn = false
    /// One card, told whether the keyboard is on it and handed the closure
    /// that opens it. That closure also moves the keyboard onto the card, so
    /// an arrow key after a click carries on from where the pointer left off.
    @ViewBuilder var card: (Disk, Bool, @escaping () -> Void) -> Card

    @State private var focus = CardFocus()
    @State private var width: CGFloat = 0

    var body: some View {
        LazyVGrid(columns: [column], spacing: singleColumn ? 0 : CardLayout.spacing) {
            ForEach(disks) { disk in
                card(disk, focus.identity == disk.identity) { open(disk) }
            }
        }
        .background { widthReader }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { move(-1); return .handled }
        .onKeyPress(.rightArrow) { move(1); return .handled }
        .onKeyPress(.upArrow) { move(-rowStride); return .handled }
        .onKeyPress(.downArrow) { move(rowStride); return .handled }
        .onKeyPress(.return) { openFocused(); return .handled }
    }

    private var rowStride: Int {
        singleColumn ? 1 : CardLayout.columns(across: width)
    }

    private var column: GridItem {
        if singleColumn { return GridItem(.flexible()) }
        return GridItem(
            .adaptive(minimum: CardLayout.minimumWidth, maximum: CardLayout.maximumWidth),
            spacing: CardLayout.spacing,
            alignment: .top
        )
    }

    /// Measured, not guessed. `.adaptive` fits as many columns as the window
    /// happens to allow, so the only honest way to know what is a row apart is
    /// to ask how wide the grid turned out.
    private var widthReader: some View {
        GeometryReader { proxy in
            Color.clear
                .onChange(of: proxy.size.width, initial: true) { width = proxy.size.width }
        }
    }

    private func move(_ offset: Int) {
        focus.move(by: offset, over: disks.map(\.identity))
    }

    private func open(_ disk: Disk) {
        focus.identity = disk.identity
        model.exploreDisk(disk)
    }

    private func openFocused() {
        guard let identity = focus.identity,
              let disk = disks.first(where: { $0.identity == identity }) else { return }
        model.exploreDisk(disk)
    }
}

/// The shape of a grid of cards.
///
/// One set of numbers, because the `GridItem` and the arrow keys are both
/// built from them: if they ever disagreed, Up and Down would move by
/// something other than a row.
enum CardLayout {

    static let minimumWidth: CGFloat = 360
    static let maximumWidth: CGFloat = 620
    static let spacing: CGFloat = 18
    /// `CardBackground`'s own corner, so a highlight drawn over one lands
    /// exactly on the card's edge instead of just inside or just outside it.
    static let radius: CGFloat = 9

    /// How many cards fit across a grid of this width, by the rule `.adaptive`
    /// uses: as many columns of at least `minimumWidth` as the space and the
    /// gaps between them allow. Never none, however narrow the window gets.
    static func columns(across width: CGFloat) -> Int {
        max(1, Int((width + spacing) / (minimumWidth + spacing)))
    }
}

/// Where the keyboard is in a grid of cards.
///
/// A value with the moving in it, so what the arrow keys do can be tested
/// without a window in front of it.
struct CardFocus: Equatable {

    var identity: VolumeIdentity?

    /// Steps `offset` cards along the order they are laid out in — one for
    /// Left and Right, a whole row for Up and Down.
    mutating func move(by offset: Int, over identities: [VolumeIdentity]) {
        guard !identities.isEmpty else {
            identity = nil
            return
        }
        // The first press lands on an end rather than in the middle of the
        // grid, and so does a press after the card that was focused has been
        // unplugged.
        guard let current = identity, let index = identities.firstIndex(of: current) else {
            identity = offset > 0 ? identities.first : identities.last
            return
        }
        // Clamped, never wrapped: Up in the top row stays in the top row.
        // Wrapping round to the far end of the grid loses where you were.
        identity = identities[min(max(index + offset, 0), identities.count - 1)]
    }
}

/// What a card looks like when it is a way in.
///
/// Drawn inside the card's own edge, so nothing moves when the pointer arrives
/// or the keyboard lands, and drawn behind the card's contents so nothing it
/// says is tinted. Neither state carries meaning of its own: they say how the
/// card can be operated, never anything about the disk.
struct CardHighlight: View {

    var isHovering = false
    var isFocused = false
    var radius: CGFloat = CardLayout.radius

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(isHovering ? Palette.accentSoft.opacity(0.5) : .clear)
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(edge, lineWidth: isHovering || isFocused ? 1.5 : 0)
            }
    }

    /// The same accent border the file list draws round the row the keyboard
    /// is on, and a lighter one under the pointer.
    private var edge: Color {
        if isFocused { return Palette.accent }
        return isHovering ? Palette.accentEdge : .clear
    }
}

extension Disk.State {

    /// The state in words. Shared, so what a card shows and what a screen
    /// reader says about it cannot drift into two different answers.
    var label: String {
        switch self {
        case .watching: "Watching"
        case .capacityOnly: "Space only"
        case .updating: "Updating files"
        case .paused: "Paused"
        case .needsAccess: "Not checked yet"
        case .map: "Disk map"
        case .locked: "Locked"
        case .disconnected: "Disconnected"
        }
    }
}

extension AppModel {

    /// What a disk card does when it is opened, wherever it is shown.
    ///
    /// A disk with no file list yet, a locked one and one that is not plugged
    /// in all open too. That screen is where what happened to them is
    /// explained, and a card that swallows the click explains nothing.
    func open(disk: Disk) {
        select(.disk(disk.identity))
    }
}
