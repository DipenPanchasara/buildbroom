// Draws the BuildBroom icon: a broom sweeping up a few blocks. Usage: swift tools/make_icon.swift <folder.iconset> <preview.png>
import AppKit

func draw(_ size: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let scale = NSAffineTransform()
    scale.scale(by: CGFloat(size) / 1024)
    scale.concat()

    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 184, yRadius: 184)
    NSGradient(starting: NSColor(srgbRed: 0.07, green: 0.42, blue: 0.45, alpha: 1),
               ending: NSColor(srgbRed: 0.16, green: 0.70, blue: 0.62, alpha: 1))!.draw(in: tile, angle: 90)

    // The broom, drawn upright and then tilted.
    NSGraphicsContext.saveGraphicsState()
    let tilt = NSAffineTransform()
    tilt.translateX(by: 560, yBy: 540)
    tilt.rotate(byDegrees: -38)
    tilt.concat()
    NSColor.white.setFill()
    NSBezierPath(roundedRect: NSRect(x: -28, y: -10, width: 56, height: 340), xRadius: 28, yRadius: 28).fill()
    NSBezierPath(roundedRect: NSRect(x: -110, y: -70, width: 220, height: 84), xRadius: 26, yRadius: 26).fill()
    NSColor(srgbRed: 1.0, green: 0.80, blue: 0.35, alpha: 1).setFill()
    let bristles = NSBezierPath()
    bristles.move(to: NSPoint(x: -108, y: -84))
    bristles.line(to: NSPoint(x: 108, y: -84))
    bristles.line(to: NSPoint(x: 170, y: -300))
    bristles.line(to: NSPoint(x: -170, y: -300))
    bristles.close()
    bristles.fill()
    NSGraphicsContext.restoreGraphicsState()

    // What gets swept away.
    for (x, y, side, alpha) in [(196.0, 250.0, 92.0, 1.0), (214.0, 392.0, 62.0, 0.8), (320.0, 190.0, 48.0, 0.65)] {
        NSColor(white: 1, alpha: alpha).setFill()
        NSBezierPath(roundedRect: NSRect(x: x, y: y, width: side, height: side), xRadius: side / 5, yRadius: side / 5).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let arguments = CommandLine.arguments
let folder = URL(fileURLWithPath: arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try draw(base).write(to: folder.appendingPathComponent("icon_\(base)x\(base).png"))
    try draw(base * 2).write(to: folder.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
try draw(256).write(to: URL(fileURLWithPath: arguments[2]))
