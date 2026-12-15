//
//  SpaceCell.swift
//  DiskBop
//

import SwiftUI

/// A recycled item in a Storage column. The primary area and Finder action
/// remain separate AppKit buttons with their own keyboard and VoiceOver actions.
final class SpaceCell: NSView {
    private let main = StorageButton()
    private var finder: StorageActionButton?
    private var action: ((Bool) -> Void)?
    private var gesture: ((Bool) -> Void)?
    var itemMenu: (() -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? { itemMenu?() }

    override init(frame: NSRect) {
        super.init(frame: frame)
        main.isBordered = false
        main.title = ""
        main.target = self
        main.action = #selector(activate)
        main.setButtonType(.momentaryChange)
        main.refusesFirstResponder = true
        main.beforePress = { [weak self] in self?.gesture = self?.action }
        main.afterPress = { [weak self] in self?.gesture = nil }
        addSubview(main)
    }

    private func enableFinderButton() {
        let finder = StorageActionButton()
        finder.image = NSImage(systemSymbolName: "arrow.up.forward.app", accessibilityDescription: nil)
        finder.imagePosition = .imageOnly
        finder.isBordered = false
        finder.contentTintColor = NSColor(Palette.inkFaint)
        finder.toolTip = "Show in Finder"
        finder.target = self
        finder.action = #selector(reveal)
        finder.refusesFirstResponder = true
        finder.beforePress = { [weak self] in self?.gesture = self?.action }
        finder.afterPress = { [weak self] in self?.gesture = nil }
        self.finder = finder
        addSubview(finder)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let reserved: CGFloat = finder?.isHidden == false ? 26 : 0
        main.frame = NSRect(x: 10, y: 1, width: max(1, bounds.width - 20 - reserved), height: 50)
        finder?.frame = NSRect(x: max(0, bounds.width - 36), y: 9, width: 26, height: 34)
    }

    func configure(canReveal: Bool, action: @escaping (Bool) -> Void) {
        self.action = action
        if canReveal, finder == nil {
            enableFinderButton()
            needsLayout = true
        } else if let finder, finder.isHidden == canReveal {
            finder.isHidden = !canReveal
            needsLayout = true
        }
    }

    func showNote(_ note: String) {
        main.update(.note(note))
    }

    func showFolder(_ folder: SpaceRow, active: Bool, focused: Bool) {
        main.update(.folder(folder, active: active, focused: focused))
    }

    func showFile(_ row: HeavyRow, active: Bool) {
        finder?.setAccessibilityLabel("Show \(row.name) in Finder")
        main.update(.file(row, active: active))
    }

    @objc private func activate() { (gesture ?? action)?(false) }
    @objc private func reveal() { (gesture ?? action)?(true) }
}

private class StorageActionButton: NSButton {
    override func menu(for event: NSEvent) -> NSMenu? { superview?.menu(for: event) }

    var beforePress: (() -> Void)?
    var afterPress: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control), let menu = menu(for: event) {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
            return
        }
        beforePress?()
        defer { afterPress?() }
        super.mouseDown(with: event)
    }
}

private final class StorageButton: StorageActionButton {
    enum Display: Equatable {
        case folder(SpaceRow, active: Bool, focused: Bool)
        case file(HeavyRow, active: Bool)
        case note(String)
    }

    private var displayItem: Display?
    private var detail = ""
    private var hovered = false
    private var tracking: NSTrackingArea?

    func update(_ next: Display) {
        guard displayItem != next else { return }
        displayItem = next
        needsDisplay = true
        switch next {
        case .folder(let row, let active, _):
            detail = [row.size, row.detail, row.badge].compactMap(\.self).joined(separator: "  ·  ")
            isEnabled = true
            setAccessibilityRole(.button)
            setAccessibilityLabel("\(row.name), \(detail)")
            setAccessibilityValue(active ? "Open" : "")
            toolTip = row.name
        case .file(let row, let active):
            detail = [row.location, row.date, row.badge].compactMap(\.self).joined(separator: "  ·  ")
            isEnabled = true
            setAccessibilityRole(.checkBox)
            setAccessibilityLabel("\(row.name), \(row.size), \(detail)")
            setAccessibilityValue(active ? 1 : 0)
            toolTip = row.name
        case .note(let note):
            isEnabled = false
            setAccessibilityRole(.staticText)
            setAccessibilityLabel(note)
            setAccessibilityValue(nil)
            toolTip = nil
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        tracking = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let painter = StoragePainter(bounds: bounds)
        switch displayItem {
        case .folder(let row, let active, let focused):
            painter.background(active: active, focused: focused, hovered: hovered || isHighlighted)
            painter.folder(row, detail: detail, active: active)
        case .file(let row, let active):
            painter.background(active: active, focused: false, hovered: hovered || isHighlighted)
            painter.file(row, detail: detail, active: active)
        case .note(let note):
            painter.note(note)
        case nil: break
        }
    }
}
