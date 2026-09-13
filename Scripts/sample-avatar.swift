#!/usr/bin/env swift
//
// sample-avatar.swift -- read the palette back out of the artwork.
//
// Run from the repository root:  swift Scripts/sample-avatar.swift
//
// Every colour in `Palette` was taken from `img/diskbop-avatar-v1.png` rather
// than invented, and this is what took them. If the avatar is ever redrawn,
// run this and move the values across: a palette that merely *goes with* the
// mascot drifts away from it, and one that *is* the mascot cannot.
//
// The probe points are fractions of the image, chosen off the rendered art.
//
import AppKit
import Foundation

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let source = root.appending(path: "img/diskbop-avatar-v1.png")

guard let data = try? Data(contentsOf: source), let art = NSBitmapImageRep(data: data) else {
    FileHandle.standardError.write(Data("cannot read \(source.path)\n".utf8))
    exit(1)
}

func hex(_ color: NSColor) -> String {
    let srgb = color.usingColorSpace(.sRGB) ?? color
    return String(
        format: "0x%02X%02X%02X",
        Int(srgb.redComponent * 255),
        Int(srgb.greenComponent * 255),
        Int(srgb.blueComponent * 255)
    )
}

struct Probe {
    let name: String
    let note: String
    let across: Double
    let down: Double
}

let probes = [
    Probe(name: "midnight", note: "the backdrop it stands on", across: 0.04, down: 0.04),
    Probe(name: "pupil", note: "its eyes, the darkest the art goes", across: 0.41, down: 0.37),
    Probe(name: "ice", note: "the cyan end of the rim", across: 0.235, down: 0.45),
    Probe(name: "blush", note: "the pink end of the rim", across: 0.73, down: 0.15),
    Probe(name: "sky", note: "the blue along the bottom rim", across: 0.28, down: 0.74),
    Probe(name: "periwinkle", note: "its arms", across: 0.175, down: 0.60),
    Probe(name: "violet", note: "its leg: the strongest colour in the piece", across: 0.40, down: 0.815),
    Probe(name: "steel", note: "the chassis face", across: 0.30, down: 0.62),
    Probe(name: "platter", note: "the bright of the platter", across: 0.62, down: 0.22),
    Probe(name: "shadow", note: "the platter in shadow", across: 0.42, down: 0.62),
]

print("Sampled from \(source.lastPathComponent) (\(art.pixelsWide)×\(art.pixelsHigh))\n")
for probe in probes {
    let column = min(art.pixelsWide - 1, Int(Double(art.pixelsWide) * probe.across))
    let row = min(art.pixelsHigh - 1, Int(Double(art.pixelsHigh) * probe.down))
    guard let color = art.colorAt(x: column, y: row) else { continue }
    print(String(
        format: "  static let %-12@ = NSColor(hex: %@)  // %@",
        probe.name as NSString,
        hex(color) as NSString,
        probe.note as NSString
    ))
}
