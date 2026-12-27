import AppKit
import BuildBroomCore

/// The app icon's broom in one colour, so the menu bar matches the app. macOS tints it for light and dark.
enum MenuBarIcon {
    static func image(for phase: RunStatus.Phase) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            drawBroom(alpha: phase == .paused || phase == .notSetUp ? 0.45 : 1)
            drawBadge(for: phase)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "BuildBroom"
        return image
    }

    private static func drawBroom(alpha: CGFloat) {
        NSGraphicsContext.saveGraphicsState()
        let tilt = NSAffineTransform()
        tilt.translateX(by: 10, yBy: 9.5)
        tilt.rotate(byDegrees: -38)
        tilt.concat()
        NSColor.black.withAlphaComponent(alpha).setFill()
        NSBezierPath(roundedRect: NSRect(x: -0.9, y: 0, width: 1.8, height: 9), xRadius: 0.9, yRadius: 0.9).fill()
        NSBezierPath(roundedRect: NSRect(x: -3, y: -1.6, width: 6, height: 2.4), xRadius: 0.8, yRadius: 0.8).fill()
        let bristles = NSBezierPath()
        bristles.move(to: NSPoint(x: -2.9, y: -2.4))
        bristles.line(to: NSPoint(x: 2.9, y: -2.4))
        bristles.line(to: NSPoint(x: 4.6, y: -8))
        bristles.line(to: NSPoint(x: -4.6, y: -8))
        bristles.close()
        bristles.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSBezierPath(rect: NSRect(x: 0.5, y: 3, width: 2.2, height: 2.2)).fill()
    }

    /// A small mark in the lower right corner: two bars when paused, a dot when waiting, a ring before setup.
    private static func drawBadge(for phase: RunStatus.Phase) {
        NSColor.black.set()
        switch phase {
        case .paused:
            NSBezierPath(rect: NSRect(x: 11.5, y: 0.5, width: 2, height: 7)).fill()
            NSBezierPath(rect: NSRect(x: 15.3, y: 0.5, width: 2, height: 7)).fill()
        case .waiting:
            NSBezierPath(ovalIn: NSRect(x: 12, y: 0.5, width: 5.5, height: 5.5)).fill()
        case .notSetUp:
            let ring = NSBezierPath(ovalIn: NSRect(x: 12, y: 1, width: 5, height: 5))
            ring.lineWidth = 1.4
            ring.stroke()
        case .idle:
            break
        }
    }
}
