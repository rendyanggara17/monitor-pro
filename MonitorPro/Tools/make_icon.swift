//
//  make_icon.swift
//  MonitorPro
//
//  Renders the app icon (emoji on a gradient squircle) and packs it as .icns.
//  Run by build.sh; no dependencies beyond AppKit and iconutil.
//
//  Usage: swift Tools/make_icon.swift <output.icns>
//

import AppKit
import Foundation

let outputPath = CommandLine.arguments.count > 1
  ? CommandLine.arguments[1]
  : "AppIcon.icns"

let topColor = NSColor(calibratedRed: 0.34, green: 0.49, blue: 1.00, alpha: 1)
let bottomColor = NSColor(calibratedRed: 0.60, green: 0.36, blue: 0.98, alpha: 1)
let emoji = "🖥️"
let accent = "✨"

/// Draws the icon at an exact pixel size so small sizes stay crisp.
func render(size: Int) -> Data {
  let s = CGFloat(size)
  let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: size,
    pixelsHigh: size,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
  )!

  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  NSGraphicsContext.current?.imageInterpolation = .high

  // macOS icon grid: ~824/1024 content with a soft drop shadow.
  let inset = s * 0.098
  let rect = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
  let radius = rect.width * 0.2237

  let shadow = NSShadow()
  shadow.shadowColor = NSColor.black.withAlphaComponent(0.30)
  shadow.shadowBlurRadius = s * 0.035
  shadow.shadowOffset = NSSize(width: 0, height: -s * 0.014)
  shadow.set()

  let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
  NSGradient(colors: [topColor, bottomColor])!.draw(in: path, angle: -90)

  // Subtle top highlight.
  NSGraphicsContext.saveGraphicsState()
  path.addClip()
  NSGradient(
    starting: NSColor.white.withAlphaComponent(0.22),
    ending: NSColor.white.withAlphaComponent(0)
  )!.draw(
    in: NSRect(x: rect.minX, y: rect.midY, width: rect.width, height: rect.height * 0.5),
    angle: -90
  )
  NSGraphicsContext.restoreGraphicsState()

  let emojiFont = NSFont(name: "Apple Color Emoji", size: s * 0.56)
    ?? .systemFont(ofSize: s * 0.56)
  let emojiAttrs: [NSAttributedString.Key: Any] = [.font: emojiFont]
  let emojiText = emoji as NSString
  let emojiBounds = emojiText.size(withAttributes: emojiAttrs)
  emojiText.draw(
    at: NSPoint(
      x: rect.midX - emojiBounds.width / 2,
      y: rect.midY - emojiBounds.height / 2
    ),
    withAttributes: emojiAttrs
  )

  // The sparkle is invisible noise below 128 px.
  if size >= 128 {
    let accentFont = NSFont(name: "Apple Color Emoji", size: s * 0.22)
      ?? .systemFont(ofSize: s * 0.22)
    let accentAttrs: [NSAttributedString.Key: Any] = [.font: accentFont]
    let accentText = accent as NSString
    let accentBounds = accentText.size(withAttributes: accentAttrs)
    accentText.draw(
      at: NSPoint(
        x: rect.maxX - accentBounds.width - s * 0.10,
        y: rect.maxY - accentBounds.height - s * 0.06
      ),
      withAttributes: accentAttrs
    )
  }

  NSGraphicsContext.restoreGraphicsState()
  return rep.representation(using: .png, properties: [:])!
}

let fileManager = FileManager.default
let iconset = URL(fileURLWithPath: NSTemporaryDirectory())
  .appendingPathComponent("MonitorPro-\(UUID().uuidString).iconset")
try fileManager.createDirectory(at: iconset, withIntermediateDirectories: true)

// Standard iconset entries: logical size + optional @2x pixel size.
let entries: [(name: String, size: Int)] = [
  ("icon_16x16.png", 16),
  ("icon_16x16@2x.png", 32),
  ("icon_32x32.png", 32),
  ("icon_32x32@2x.png", 64),
  ("icon_128x128.png", 128),
  ("icon_128x128@2x.png", 256),
  ("icon_256x256.png", 256),
  ("icon_256x256@2x.png", 512),
  ("icon_512x512.png", 512),
  ("icon_512x512@2x.png", 1024),
]

for entry in entries {
  let data = render(size: entry.size)
  try data.write(to: iconset.appendingPathComponent(entry.name))
}

let output = URL(fileURLWithPath: outputPath)
try? fileManager.createDirectory(
  at: output.deletingLastPathComponent(),
  withIntermediateDirectories: true
)

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try iconutil.run()
iconutil.waitUntilExit()
try? fileManager.removeItem(at: iconset)

guard iconutil.terminationStatus == 0 else {
  FileHandle.standardError.write(Data("iconutil failed\n".utf8))
  exit(1)
}
print("Icon: \(output.path)")
