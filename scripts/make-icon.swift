// Renders the Ferry app icon (1024x1024 PNG).  usage: swift make-icon.swift out.png
import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon-1024.png"

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

// macOS icon grid: 824pt rounded square centred in 1024
let inset: CGFloat = 100
let rect = NSRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
let path = NSBezierPath(roundedRect: rect, xRadius: 185, yRadius: 185)
NSGradient(colors: [NSColor(red: 0.05, green: 0.42, blue: 0.85, alpha: 1),
                    NSColor(red: 0.02, green: 0.20, blue: 0.48, alpha: 1)])!
    .draw(in: path, angle: -90)

// water lines
NSColor.white.withAlphaComponent(0.18).setStroke()
for i in 0..<3 {
    let y = inset + 150 + CGFloat(i) * 55
    let wave = NSBezierPath()
    wave.lineWidth = 18
    wave.lineCapStyle = .round
    wave.move(to: NSPoint(x: inset + 120, y: y))
    var x = inset + 120
    while x < size - inset - 120 {
        wave.curve(to: NSPoint(x: x + 120, y: y), controlPoint1: NSPoint(x: x + 30, y: y + 25), controlPoint2: NSPoint(x: x + 90, y: y - 25))
        x += 120
    }
    wave.stroke()
}

// ferry symbol
let cfg = NSImage.SymbolConfiguration(pointSize: 470, weight: .semibold)
    .applying(.init(paletteColors: [.white]))
if let sym = NSImage(systemSymbolName: "ferry.fill", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
    let s = sym.size
    sym.draw(in: NSRect(x: (size - s.width) / 2, y: (size - s.height) / 2 + 60, width: s.width, height: s.height))
}

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("icon written: \(out)")
