// Renders the PiPSnap app icon as a 1024×1024 PNG.
// Usage: swift Tools/make_icon.swift <output.png>
import Cocoa

let side = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

// Background tile (standard macOS icon proportions: 824pt tile on a 1024pt canvas).
let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = NSBezierPath(roundedRect: tile, xRadius: 186, yRadius: 186)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.3).cgColor)
color(0x2B2F8F).setFill()
tilePath.fill()
ctx.restoreGState()
NSGradient(colors: [color(0x7A5CFF), color(0x3D7BFF), color(0x16C2F2)])!.draw(in: tilePath, angle: -55)

// Soft highlight across the top half.
ctx.saveGState()
tilePath.addClip()
NSGradient(colors: [NSColor.white.withAlphaComponent(0.22), NSColor.white.withAlphaComponent(0)])!
    .draw(in: NSRect(x: 100, y: 512, width: 824, height: 412), angle: -90)
ctx.restoreGState()

// The "screen".
let screen = NSRect(x: 212, y: 300, width: 600, height: 424)
let screenPath = NSBezierPath(roundedRect: screen, xRadius: 56, yRadius: 56)
color(0x0B1040, 0.28).setFill()
screenPath.fill()
NSColor.white.withAlphaComponent(0.95).setStroke()
screenPath.lineWidth = 26
screenPath.stroke()

// 3×3 snap points; the top-right one holds the PiP window.
let cols: [CGFloat] = [screen.minX + 112, screen.midX, screen.maxX - 112]
let rows: [CGFloat] = [screen.maxY - 96, screen.midY, screen.minY + 96]   // top → bottom
for (r, y) in rows.enumerated() {
    for (c, x) in cols.enumerated() where !(r == 0 && c == 2) {
        NSColor.white.withAlphaComponent(0.6).setFill()
        NSBezierPath(ovalIn: NSRect(x: x - 19, y: y - 19, width: 38, height: 38)).fill()
    }
}

// PiP window snapped into the top-right corner.
let pip = NSRect(x: screen.maxX - 44 - 190, y: screen.maxY - 44 - 122, width: 190, height: 122)
let pipPath = NSBezierPath(roundedRect: pip, xRadius: 26, yRadius: 26)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0x0B1040, 0.55).cgColor)
NSColor.white.setFill()
pipPath.fill()
ctx.restoreGState()

// Play triangle inside the PiP window.
let tri = NSBezierPath()
let cx = pip.midX + 4, cy = pip.midY, h: CGFloat = 26
tri.move(to: NSPoint(x: cx - 20, y: cy + h))
tri.line(to: NSPoint(x: cx + 25, y: cy))
tri.line(to: NSPoint(x: cx - 20, y: cy - h))
tri.close()
tri.lineJoinStyle = .round
tri.lineWidth = 12
color(0x4A6CFF).setFill()
color(0x4A6CFF).setStroke()
tri.fill()
tri.stroke()

NSGraphicsContext.current = nil
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
