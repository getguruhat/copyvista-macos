// Draws CopyVistaIcon.png (1024 px) and CopyVistaIcon.icns. Run: swift make-icon.swift
import AppKit

let size = 1024.0
let image = NSImage(size: NSSize(width: size, height: size))
image.lockFocus()
let inset = size * 0.09
let rect = NSRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
let tile = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)
NSGradient(starting: NSColor(red: 0.16, green: 0.42, blue: 0.98, alpha: 1),
           ending: NSColor(red: 0.10, green: 0.72, blue: 0.78, alpha: 1))!.draw(in: tile, angle: -60)
let config = NSImage.SymbolConfiguration(pointSize: size * 0.5, weight: .medium)
    .applying(.init(paletteColors: [.white]))
if let symbol = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
    let s = symbol.size
    symbol.draw(in: NSRect(x: (size - s.width) / 2, y: (size - s.height) / 2, width: s.width, height: s.height))
}
// GuruHat's gold sparkle.
let cx = size * 0.72, cy = size * 0.71, r = size * 0.085
let spark = NSBezierPath()
spark.move(to: NSPoint(x: cx, y: cy + r))
spark.curve(to: NSPoint(x: cx + r, y: cy), controlPoint1: NSPoint(x: cx + r * 0.1, y: cy + r * 0.2), controlPoint2: NSPoint(x: cx + r * 0.2, y: cy + r * 0.1))
spark.curve(to: NSPoint(x: cx, y: cy - r), controlPoint1: NSPoint(x: cx + r * 0.2, y: cy - r * 0.1), controlPoint2: NSPoint(x: cx + r * 0.1, y: cy - r * 0.2))
spark.curve(to: NSPoint(x: cx - r, y: cy), controlPoint1: NSPoint(x: cx - r * 0.1, y: cy - r * 0.2), controlPoint2: NSPoint(x: cx - r * 0.2, y: cy - r * 0.1))
spark.curve(to: NSPoint(x: cx, y: cy + r), controlPoint1: NSPoint(x: cx - r * 0.2, y: cy + r * 0.1), controlPoint2: NSPoint(x: cx - r * 0.1, y: cy + r * 0.2))
NSColor(red: 0.965, green: 0.706, blue: 0.055, alpha: 1).setFill()
spark.fill()
image.unlockFocus()

let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "CopyVistaIcon.png"))

let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("CopyVista.iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for px in [16, 32, 64, 128, 256, 512, 1024] {
    let small = NSImage(size: NSSize(width: px, height: px))
    small.lockFocus()
    NSGraphicsContext.current?.imageInterpolation = .high
    image.draw(in: NSRect(x: 0, y: 0, width: px, height: px))
    small.unlockFocus()
    let data = NSBitmapImageRep(data: small.tiffRepresentation!)!.representation(using: .png, properties: [:])!
    if px <= 512 { try! data.write(to: iconset.appendingPathComponent("icon_\(px)x\(px).png")) }
    if px >= 32 { try! data.write(to: iconset.appendingPathComponent("icon_\(px / 2)x\(px / 2)@2x.png")) }
}
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", "CopyVistaIcon.icns"]
try! task.run(); task.waitUntilExit()
