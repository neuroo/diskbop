#!/usr/bin/env swift
// Run from the repository root: swift Scripts/make-menu-icon.swift
// The SVG is the editable source; AppKit exports PNGs without dependencies.
import AppKit
import Foundation

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let directory = root.appendingPathComponent("img/menu-bar")
let assetSet = directory.appendingPathComponent("DiskBopTemplate.imageset")
let source = directory.appendingPathComponent("DiskBopTemplate.svg")
guard let glyph = NSImage(contentsOf: source) else {
    fatalError("Cannot read \(source.path)")
}
try FileManager.default.createDirectory(at: assetSet, withIntermediateDirectories: true)

func bitmap(width: Int, height: Int) -> NSBitmapImageRep {
    guard let result = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: width,
        pixelsHigh: height,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { fatalError("Cannot create bitmap") }
    return result
}

func draw(into bitmap: NSBitmapImageRep, body: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSGraphicsContext.current?.imageInterpolation = .high
    body()
}

func render(size: Int) -> NSBitmapImageRep {
    let result = bitmap(width: size, height: size)
    draw(into: result) {
        NSColor.clear.setFill()
        NSRect(origin: .zero, size: CGSize(width: size, height: size)).fill(using: .copy)
        glyph.draw(
            in: NSRect(origin: .zero, size: CGSize(width: size, height: size)),
            from: .zero,
            operation: .sourceOver,
            fraction: 1
        )
    }
    return result
}

func write(_ bitmap: NSBitmapImageRep, to path: URL) throws {
    guard let data = bitmap.representation(using: .png, properties: [:]) else {
        fatalError("Cannot encode \(path.path)")
    }
    try data.write(to: path)
    print("\(path.lastPathComponent): \(bitmap.pixelsWide) × \(bitmap.pixelsHigh)")
}

for (size, name, folder) in [
    (18, "DiskBopTemplate.png", assetSet),
    (36, "DiskBopTemplate@2x.png", assetSet),
    (54, "DiskBopTemplate@3x.png", directory),
    (440, "DiskBopTemplate-master.png", directory),
] {
    try write(render(size: size), to: folder.appendingPathComponent(name))
}

let contents: [String: Any] = [
    "images": [
        ["idiom": "mac", "filename": "DiskBopTemplate.png", "scale": "1x"],
        ["idiom": "mac", "filename": "DiskBopTemplate@2x.png", "scale": "2x"],
    ],
    "info": ["author": "xcode", "version": 1],
    "properties": ["template-rendering-intent": "template"],
]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: assetSet.appendingPathComponent("Contents.json"))

func label(_ text: String, left: CGFloat, bottom: CGFloat, color: NSColor, size: CGFloat = 12) {
    (text as NSString).draw(at: NSPoint(x: left, y: bottom), withAttributes: [
        .font: NSFont.systemFont(ofSize: size), .foregroundColor: color,
    ])
}

func drawTinted(size: Int, left: CGFloat, bottom: CGFloat, tint: NSColor) {
    let raster = render(size: size)
    guard let cgImage = raster.cgImage,
          let context = NSGraphicsContext.current?.cgContext else { return }
    context.saveGState()
    context.clip(to: CGRect(x: left, y: bottom, width: CGFloat(size), height: CGFloat(size)), mask: cgImage)
    context.setFillColor(tint.cgColor)
    context.fill(CGRect(x: left, y: bottom, width: CGFloat(size), height: CGFloat(size)))
    context.restoreGState()
}

let preview = bitmap(width: 800, height: 340)
draw(into: preview) {
    for (offset, background, foreground) in [
        (CGFloat(0), NSColor(white: 0.96, alpha: 1), NSColor(white: 0.05, alpha: 1)),
        (CGFloat(400), NSColor(srgbRed: 0.105, green: 0.125, blue: 0.16, alpha: 1), NSColor.white),
    ] {
        background.setFill()
        NSRect(x: offset, y: 0, width: 400, height: 340).fill()
        label("DISKBOP", left: offset + 166, bottom: 306, color: foreground, size: 11)
        drawTinted(size: 112, left: offset + 144, bottom: 153, tint: foreground)
        for (index, size) in [16, 18, 22, 24].enumerated() {
            let center = offset + 104 + CGFloat(index * 64)
            drawTinted(size: size, left: center - CGFloat(size) / 2, bottom: 75, tint: foreground)
            label(
                "\(size) px",
                left: center - 16,
                bottom: 46,
                color: foreground.withAlphaComponent(0.65),
                size: 10
            )
        }
    }
}
try write(preview, to: directory.appendingPathComponent("preview.png"))
