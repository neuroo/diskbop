#!/usr/bin/env swift
//
// make-icons.swift -- build the app's image assets from img/.
//
// Run from the repository root:  swift Scripts/make-icons.swift
//
// Produces:
//   App/Assets.xcassets/MenuBarIcon.imageset   the template glyph, tinted by macOS
//   App/Assets.xcassets/Mascot.imageset        the avatar with its backdrop removed
//   App/AppIcon.iconset                        every size iconutil wants
//
// The avatar is generated art on a flat navy backdrop, which is right for a
// README and wrong inside a window: on the app's lavender it would be a dark
// box. The backdrop is removed here rather than by hand, so re-running this
// after a new avatar lands needs no touch-up.
//
import AppKit
import Foundation

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let assets = root.appending(path: "App/Assets.xcassets")
let avatarURL = root.appending(path: "img/diskbop-avatar-v1.png")

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

/// Premultiplied, which is the only format Core Graphics will draw into. That
/// matters for the backdrop removal below: clearing a pixel there means
/// zeroing all four components, not just the alpha, or the colour left behind
/// is scaled back up when the image is resized.
func bitmap(_ size: Int) -> NSBitmapImageRep {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: size * 4,
        bitsPerPixel: 32
    ) else { fail("cannot create a \(size)px bitmap") }
    return rep
}

func draw(into rep: NSBitmapImageRep, _ body: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    // A fresh bitmap's memory is not guaranteed to be anything in particular,
    // and drawing over it leaves whatever was there showing through the
    // transparent parts. Skipping this put a navy square behind the mascot.
    NSColor.clear.setFill()
    NSRect(origin: .zero, size: CGSize(width: rep.pixelsWide, height: rep.pixelsHigh))
        .fill(using: .copy)
    body()
}

func write(_ rep: NSBitmapImageRep, to url: URL) {
    guard let data = rep.representation(using: .png, properties: [:]) else {
        fail("cannot encode \(url.lastPathComponent)")
    }
    try? FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true
    )
    do { try data.write(to: url) } catch { fail("cannot write \(url.path): \(error)") }
    print("  \(url.lastPathComponent): \(rep.pixelsWide)×\(rep.pixelsHigh)")
}

func writeContents(_ entries: [[String: String]], to folder: URL, template: Bool = false) {
    var contents: [String: Any] = [
        "images": entries,
        "info": ["version": 1, "author": "xcode"],
    ]
    if template { contents["properties"] = ["template-rendering-intent": "template"] }
    guard let data = try? JSONSerialization.data(
        withJSONObject: contents, options: [.prettyPrinted, .sortedKeys]
    ) else { fail("cannot encode Contents.json") }
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try? data.write(to: folder.appending(path: "Contents.json"))
}

// ---------------------------------------------------------------- the mascot

/// Clears the flat backdrop, working in from the edges.
///
/// A plain "every navy pixel becomes transparent" pass would punch holes in
/// the character's own dark eyes, so this only clears pixels reachable from
/// the border — the eyes are surrounded by the body and never reached.
func removingBackdrop(_ source: NSBitmapImageRep) -> NSBitmapImageRep {
    let width = source.pixelsWide
    let height = source.pixelsHigh
    let result = bitmap(max(width, height))
    draw(into: result) {
        source.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
    }
    guard let pixels = result.bitmapData else { return result }

    struct Pixel {
        var red: Int
        var green: Int
        var blue: Int
    }

    func colorAt(_ index: Int) -> Pixel {
        Pixel(
            red: Int(pixels[index]),
            green: Int(pixels[index + 1]),
            blue: Int(pixels[index + 2])
        )
    }
    let seed = colorAt(0)
    // Generous, because the backdrop carries a soft vignette that would
    // otherwise survive as a halo, and still far from the character's own lit
    // edges.
    let tolerance = 76

    var queue: [Int] = []
    var seen = [Bool](repeating: false, count: width * height)
    for column in 0..<width {
        queue.append(column)
        queue.append((height - 1) * width + column)
    }
    for row in 0..<height {
        queue.append(row * width)
        queue.append(row * width + width - 1)
    }

    var head = 0
    while head < queue.count {
        let point = queue[head]
        head += 1
        guard point >= 0, point < width * height, !seen[point] else { continue }
        let pixel = colorAt(point * 4)
        guard abs(pixel.red - seed.red) <= tolerance,
              abs(pixel.green - seed.green) <= tolerance,
              abs(pixel.blue - seed.blue) <= tolerance else { continue }
        seen[point] = true
        // All four components, not just alpha: a cleared pixel has to be
        // nothing at all, whichever way the buffer is later interpreted.
        for component in 0..<4 { pixels[point * 4 + component] = 0 }

        let column = point % width
        if column > 0 { queue.append(point - 1) }
        if column < width - 1 { queue.append(point + 1) }
        if point >= width { queue.append(point - width) }
        if point + width < width * height { queue.append(point + width) }
    }
    return result
}

guard let avatarData = try? Data(contentsOf: avatarURL),
      let avatar = NSBitmapImageRep(data: avatarData) else {
    fail("cannot read \(avatarURL.path)")
}

print("Mascot")
let cutout = removingBackdrop(avatar)
let cutoutImage = NSImage(size: NSSize(width: cutout.pixelsWide, height: cutout.pixelsHigh))
cutoutImage.addRepresentation(cutout)

let mascotSet = assets.appending(path: "Mascot.imageset")
for (scale, size) in [("1x", 128), ("2x", 256), ("3x", 384)] {
    let rep = bitmap(size)
    draw(into: rep) {
        cutoutImage.draw(
            in: NSRect(x: 0, y: 0, width: size, height: size),
            from: .zero,
            operation: .sourceOver,
            fraction: 1
        )
    }
    write(rep, to: mascotSet.appending(path: "Mascot@\(scale).png"))
}
writeContents(
    [
        ["idiom": "universal", "scale": "1x", "filename": "Mascot@1x.png"],
        ["idiom": "universal", "scale": "2x", "filename": "Mascot@2x.png"],
        ["idiom": "universal", "scale": "3x", "filename": "Mascot@3x.png"],
    ],
    to: mascotSet
)

// ------------------------------------------------------------ the menu glyph

print("Menu bar icon")
let glyphSource = root.appending(path: "img/menu-bar/DiskBopTemplate.svg")
guard let glyph = NSImage(contentsOf: glyphSource) else { fail("cannot read \(glyphSource.path)") }
let menuSet = assets.appending(path: "MenuBarIcon.imageset")
for (scale, size) in [("1x", 18), ("2x", 36), ("3x", 54)] {
    let rep = bitmap(size)
    draw(into: rep) {
        glyph.draw(
            in: NSRect(x: 0, y: 0, width: size, height: size),
            from: .zero,
            operation: .sourceOver,
            fraction: 1
        )
    }
    write(rep, to: menuSet.appending(path: "MenuBarIcon@\(scale).png"))
}
writeContents(
    [
        ["idiom": "universal", "scale": "1x", "filename": "MenuBarIcon@1x.png"],
        ["idiom": "universal", "scale": "2x", "filename": "MenuBarIcon@2x.png"],
        ["idiom": "universal", "scale": "3x", "filename": "MenuBarIcon@3x.png"],
    ],
    to: menuSet,
    template: true
)

// -------------------------------------------------------------- the app icon

print("App icon")
/// macOS icons are a rounded square with the artwork inset, not a full-bleed
/// image: a square icon among rounded ones looks like a mistake in the Dock.
func appIcon(size: Int) -> NSBitmapImageRep {
    let rep = bitmap(size)
    let side = CGFloat(size)
    draw(into: rep) {
        let inset = side * 0.06
        let plate = NSRect(x: inset, y: inset, width: side - inset * 2, height: side - inset * 2)
        let shape = NSBezierPath(roundedRect: plate, xRadius: side * 0.225, yRadius: side * 0.225)
        NSGradient(
            starting: NSColor(srgbRed: 0.16, green: 0.14, blue: 0.30, alpha: 1),
            ending: NSColor(srgbRed: 0.07, green: 0.07, blue: 0.16, alpha: 1)
        )?.draw(in: shape, angle: -90)
        shape.addClip()
        let art = plate.insetBy(dx: plate.width * 0.04, dy: plate.height * 0.04)
        cutoutImage.draw(in: art, from: .zero, operation: .sourceOver, fraction: 1)
    }
    return rep
}

let iconset = root.appending(path: "App/AppIcon.iconset")
for (name, size) in [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
] {
    write(appIcon(size: size), to: iconset.appending(path: "\(name).png"))
}
