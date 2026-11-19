// Renders Resources/AppIcon.icns: a dark macOS-style squircle containing a tiny
// switcher panel with three app tiles, the middle one selected.
// Run: swift scripts/make-icon.swift && (see build.sh)
import AppKit

let size: CGFloat = 1024
let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
    // Apple icon grid: 824pt body centred in 1024, ~185pt corner radius.
    let body = NSRect(x: 100, y: 100, width: 824, height: 824)
    let shape = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)
    NSGraphicsContext.current?.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowOffset = NSSize(width: 0, height: -12)
    shadow.shadowBlurRadius = 28
    shadow.set()
    NSColor.black.setFill(); shape.fill()
    NSGraphicsContext.current?.restoreGraphicsState()
    NSGradient(starting: NSColor(calibratedRed: 0.27, green: 0.29, blue: 0.34, alpha: 1),
               ending: NSColor(calibratedRed: 0.10, green: 0.11, blue: 0.13, alpha: 1))!
        .draw(in: shape, angle: -90)

    // Panel
    let panel = NSRect(x: 170, y: 382, width: 684, height: 260)
    NSColor.white.withAlphaComponent(0.13).setFill()
    NSBezierPath(roundedRect: panel, xRadius: 56, yRadius: 56).fill()

    // Selection highlight behind the middle tile
    let tile: CGFloat = 168, gap: CGFloat = 40
    let startX = panel.midX - (tile * 3 + gap * 2) / 2
    let y = panel.midY - tile / 2
    let hl = NSRect(x: startX + tile + gap - 18, y: y - 18, width: tile + 36, height: tile + 36)
    NSColor.black.withAlphaComponent(0.45).setFill()
    NSBezierPath(roundedRect: hl, xRadius: 40, yRadius: 40).fill()

    let colors: [(NSColor, NSColor)] = [
        (NSColor(calibratedRed: 1.00, green: 0.62, blue: 0.25, alpha: 1), NSColor(calibratedRed: 0.95, green: 0.38, blue: 0.20, alpha: 1)),
        (NSColor(calibratedRed: 0.35, green: 0.68, blue: 1.00, alpha: 1), NSColor(calibratedRed: 0.16, green: 0.42, blue: 0.96, alpha: 1)),
        (NSColor(calibratedRed: 0.42, green: 0.88, blue: 0.55, alpha: 1), NSColor(calibratedRed: 0.17, green: 0.68, blue: 0.40, alpha: 1)),
    ]
    for (i, (top, bottom)) in colors.enumerated() {
        let r = NSRect(x: startX + CGFloat(i) * (tile + gap), y: y, width: tile, height: tile)
        NSGradient(starting: top, ending: bottom)!.draw(in: NSBezierPath(roundedRect: r, xRadius: 38, yRadius: 38), angle: -90)
    }

    // Name label under the selected tile
    let label = NSRect(x: panel.midX - 80, y: panel.minY - 92, width: 160, height: 26)
    NSColor.white.withAlphaComponent(0.55).setFill()
    NSBezierPath(roundedRect: label, xRadius: 13, yRadius: 13).fill()
    return true
}

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon-1024.png"
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
image.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
