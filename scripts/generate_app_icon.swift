#!/usr/bin/env swift

import AppKit
import Foundation

let outputPath: String
if CommandLine.arguments.count > 1 {
    outputPath = CommandLine.arguments[1]
} else {
    let distDir = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("dist")
    try? FileManager.default.createDirectory(at: distDir, withIntermediateDirectories: true)
    outputPath = distDir.appendingPathComponent("AppIcon-1024.png").path
}

let size = CGSize(width: 1024, height: 1024)
let image = NSImage(size: size, flipped: false) { rect in
    // Background — deep charcoal with slight warmth
    let bgColor = NSColor(calibratedRed: 0.12, green: 0.12, blue: 0.14, alpha: 1.0)
    bgColor.setFill()
    NSBezierPath(roundedRect: rect, xRadius: 228, yRadius: 228).fill()

    // Red accent stripe (diagonal, represents R3D)
    let redColor = NSColor(calibratedRed: 0.85, green: 0.15, blue: 0.15, alpha: 1.0)
    redColor.setFill()
    let stripe = NSBezierPath()
    stripe.move(to: NSPoint(x: 580, y: 0))
    stripe.line(to: NSPoint(x: 1024, y: 0))
    stripe.line(to: NSPoint(x: 1024, y: 444))
    stripe.close()
    stripe.fill()

    // "NEV" text top-left
    let nefAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 160, weight: .bold),
        .foregroundColor: NSColor.white.withAlphaComponent(0.9),
    ]
    let nefString = NSAttributedString(string: "NEV", attributes: nefAttrs)
    nefString.draw(at: NSPoint(x: 100, y: 560))

    // Arrow
    let arrowAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 120, weight: .medium),
        .foregroundColor: NSColor.white.withAlphaComponent(0.5),
    ]
    let arrowString = NSAttributedString(string: "→", attributes: arrowAttrs)
    arrowString.draw(at: NSPoint(x: 380, y: 400))

    // "R3D" text bottom-right
    let r3dAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 160, weight: .heavy),
        .foregroundColor: NSColor(calibratedRed: 1.0, green: 0.3, blue: 0.3, alpha: 1.0),
    ]
    let r3dString = NSAttributedString(string: "R3D", attributes: r3dAttrs)
    r3dString.draw(at: NSPoint(x: 500, y: 180))

    return true
}

guard let tiffData = image.tiffRepresentation,
      let bitmap = NSBitmapImageRep(data: tiffData),
      let pngData = bitmap.representation(using: .png, properties: [:])
else {
    fputs("Failed to generate icon\n", stderr)
    exit(1)
}

try pngData.write(to: URL(fileURLWithPath: outputPath))
print("Generated app icon: \(outputPath)")
