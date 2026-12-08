import AppKit

/// The "loop" glyph from the pen.dev design, in its 18 pt grid: three arcs that keep turning,
/// and once something is orphaned, an open loop with one piece flung out plus the count.
enum MenuBarIcon {
    private static let center = NSPoint(x: 9, y: 9)
    private static let radius: CGFloat = 6.4
    private static let calmArcs: [(CGFloat, CGFloat)] = [(0, 90), (120, 210), (240, 330)]
    private static let alertArc: (CGFloat, CGFloat) = (30, 240)

    static func image(orphans: Int) -> NSImage {
        let count = orphans > 0 ? NSAttributedString(string: "\(orphans)", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold),
            .foregroundColor: NSColor.black,
        ]) : nil
        let countSize = count?.size() ?? .zero
        let width = 18 + (count == nil ? 0 : 3 + ceil(countSize.width))
        let image = NSImage(size: NSSize(width: width, height: 18), flipped: true) { _ in
            let loop = NSBezierPath()
            loop.lineWidth = 1.7
            loop.lineCapStyle = .round
            for (start, end) in orphans > 0 ? [alertArc] : calmArcs {
                loop.move(to: point(at: start, distance: radius))
                loop.appendArc(withCenter: center, radius: radius, startAngle: start, endAngle: end, clockwise: false)
            }
            NSColor.black.set()
            loop.stroke()
            if let count {
                let piece = point(at: 315, distance: 7.92)
                NSBezierPath(ovalIn: NSRect(x: piece.x - 1.95, y: piece.y - 1.95, width: 3.9, height: 3.9)).fill()
                count.draw(at: NSPoint(x: 21, y: (18 - countSize.height) / 2))
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Angles turn clockwise from 3 o'clock, as in the design's y-down SVG.
    private static func point(at degrees: CGFloat, distance: CGFloat) -> NSPoint {
        let radians = degrees * .pi / 180
        return NSPoint(x: center.x + distance * cos(radians), y: center.y + distance * sin(radians))
    }
}
