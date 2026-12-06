// The KeyMaster Pro app icon: a screen on its stand with a K on it, drawn as shapes so it is sharp at every size.
// Usage: swift Tools/make_keymaster_icon.swift <out dir>   (writes AppIcon.icns; copy it to Resources/)
import AppKit

let outDir = URL(fileURLWithPath: CommandLine.arguments[1])
let night = NSColor(srgbRed: 0.07, green: 0.08, blue: 0.11, alpha: 1)
let night2 = NSColor(srgbRed: 0.13, green: 0.15, blue: 0.21, alpha: 1)
let gold = NSColor(srgbRed: 0.96, green: 0.74, blue: 0.26, alpha: 1)
let rim = NSColor(srgbRed: 0.30, green: 0.33, blue: 0.40, alpha: 1)

func draw(_ size: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let k = size / 1024
    func R(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect { NSRect(x: x * k, y: (1024 - y - h) * k, width: w * k, height: h * k) }
    // The macOS tile: 824 of 1024, rounded.
    let tile = NSBezierPath(roundedRect: R(100, 100, 824, 824), xRadius: 185 * k, yRadius: 185 * k)
    NSGradient(starting: night2, ending: night)!.draw(in: tile, angle: -90)
    // The screen, its stand and foot.
    let screen = NSBezierPath(roundedRect: R(212, 262, 600, 372), xRadius: 34 * k, yRadius: 34 * k)
    rim.setStroke(); screen.lineWidth = 22 * k; screen.stroke()
    NSColor.black.withAlphaComponent(0.55).setFill(); screen.fill()
    rim.setFill()
    NSBezierPath(rect: R(488, 640, 48, 74)).fill()
    NSBezierPath(roundedRect: R(382, 708, 260, 28), xRadius: 14 * k, yRadius: 14 * k).fill()
    // The K, as three strokes.
    gold.setStroke()
    let kPath = NSBezierPath()
    kPath.lineWidth = 62 * k; kPath.lineCapStyle = .round; kPath.lineJoinStyle = .round
    func P(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x * k, y: (1024 - y) * k) }
    kPath.move(to: P(440, 338)); kPath.line(to: P(440, 558))
    kPath.move(to: P(586, 338)); kPath.line(to: P(446, 456)); kPath.line(to: P(592, 558))
    kPath.stroke()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let set = outDir.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for (pts, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let name = "icon_\(pts)x\(pts)" + (scale == 2 ? "@2x" : "") + ".png"
    try! draw(CGFloat(pts * scale)).representation(using: .png, properties: [:])!.write(to: set.appendingPathComponent(name))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", outDir.appendingPathComponent("AppIcon.icns").path]
try! p.run(); p.waitUntilExit()
