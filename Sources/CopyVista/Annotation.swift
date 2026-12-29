import AppKit

enum Tool: Int, CaseIterable {
    case move, rect, ellipse, arrow, line, pen, marker, magnifier, pixelate, text

    var symbol: String {
        switch self {
        case .move: return "cursorarrow"
        case .rect: return "rectangle"
        case .ellipse: return "circle"
        case .arrow: return "arrow.up.right"
        case .line: return "line.diagonal"
        case .pen: return "pencil.tip"
        case .marker: return "highlighter"
        case .magnifier: return "plus.magnifyingglass"
        case .pixelate: return "square.grid.3x3.fill"
        case .text: return "textformat"
        }
    }

    var title: String {
        switch self {
        case .move: return "Move / resize selection"
        case .rect: return "Rectangle"
        case .ellipse: return "Ellipse"
        case .arrow: return "Arrow"
        case .line: return "Line"
        case .pen: return "Pen"
        case .marker: return "Marker"
        case .magnifier: return "Magnifier: zoom in on a detail"
        case .pixelate: return "Pixelate: hide passwords, keys or faces"
        case .text: return "Text"
        }
    }

    var annotationKind: Annotation.Kind? {
        switch self {
        case .move: return nil
        case .rect: return .rect
        case .ellipse: return .ellipse
        case .arrow: return .arrow
        case .line: return .line
        case .pen: return .pen
        case .marker: return .marker
        case .magnifier: return .magnifier
        case .pixelate: return .pixelate
        case .text: return .text
        }
    }
}

/// One drawn item. Coordinates are in the overlay view's (flipped, top-left origin) point space.
final class Annotation {
    enum Kind { case rect, ellipse, arrow, line, pen, marker, magnifier, pixelate, text }

    let kind: Kind
    var color: NSColor
    var width: CGFloat
    var start: CGPoint
    var end: CGPoint
    var points: [CGPoint] = []
    var text = ""
    /// Magnifier only: the screen snapshot to zoom into, its pixels per point, and the zoom factor.
    var source: CGImage?
    var pixelScale: CGFloat = 1
    var zoom: CGFloat = 2

    init(kind: Kind, color: NSColor, width: CGFloat, start: CGPoint) {
        self.kind = kind
        self.color = color
        self.width = width
        self.start = start
        self.end = start
    }

    var rect: CGRect {
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
               width: abs(end.x - start.x), height: abs(end.y - start.y))
    }

    var font: NSFont { .systemFont(ofSize: 10 + width * 4, weight: .semibold) }

    /// Draws into the current NSGraphicsContext (which must be flipped).
    func draw() {
        color.setStroke()
        color.setFill()
        switch kind {
        case .rect:
            let p = NSBezierPath(rect: rect)
            p.lineWidth = width
            p.lineJoinStyle = .miter
            p.stroke()
        case .ellipse:
            let p = NSBezierPath(ovalIn: rect)
            p.lineWidth = width
            p.stroke()
        case .line:
            let p = NSBezierPath()
            p.move(to: start)
            p.line(to: end)
            p.lineWidth = width
            p.lineCapStyle = .round
            p.stroke()
        case .arrow:
            drawArrow()
        case .pen:
            strokePolyline(width: width, alpha: 1, cap: .round)
        case .marker:
            strokePolyline(width: width * 4, alpha: 0.4, cap: .butt)
        case .magnifier:
            drawMagnifier()
        case .pixelate:
            drawPixelate()
        case .text:
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            NSAttributedString(string: text, attributes: attrs).draw(at: start)
        }
    }

    /// The dragged rectangle is the area to magnify; the zoomed copy is drawn over it, centred, in a rounded frame.
    private func drawMagnifier() {
        let area = rect
        guard area.width > 2, area.height > 2, let source else { return }
        let inset = CGRect(x: area.midX - area.width * zoom / 2, y: area.midY - area.height * zoom / 2,
                           width: area.width * zoom, height: area.height * zoom)
        let pixels = CGRect(x: area.minX * pixelScale, y: area.minY * pixelScale,
                            width: area.width * pixelScale, height: area.height * pixelScale)
            .integral.intersection(CGRect(x: 0, y: 0, width: source.width, height: source.height))
        guard !pixels.isEmpty, let crop = source.cropping(to: pixels) else { return }
        let radius = min(14, min(inset.width, inset.height) / 5)
        let frame = NSBezierPath(roundedRect: inset, xRadius: radius, yRadius: radius)

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.4)
        shadow.shadowBlurRadius = 14
        shadow.shadowOffset = NSSize(width: 0, height: -3)
        shadow.set()
        NSColor.white.setFill()
        frame.fill()
        frame.addClip()
        NSGraphicsContext.current?.imageInterpolation = .high
        NSImage(cgImage: crop, size: inset.size)
            .draw(in: inset, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()

        color.setStroke()
        frame.lineWidth = max(2, width)
        frame.stroke()
    }

    /// Redaction: the dragged area is replaced with large blocks of its average colour. The original
    /// pixels are not kept in the output, so the content can't be recovered from the saved image.
    private func drawPixelate() {
        let area = rect
        guard area.width > 1, area.height > 1, let source else { return }
        let pixels = CGRect(x: area.minX * pixelScale, y: area.minY * pixelScale,
                            width: area.width * pixelScale, height: area.height * pixelScale)
            .integral.intersection(CGRect(x: 0, y: 0, width: source.width, height: source.height))
        guard !pixels.isEmpty, let crop = source.cropping(to: pixels) else { return }
        let block = max(8, 6 + width * 2) * pixelScale
        let cols = max(1, Int((CGFloat(crop.width) / block).rounded(.up)))
        let rows = max(1, Int((CGFloat(crop.height) / block).rounded(.up)))
        guard let ctx = CGContext(data: nil, width: cols, height: rows, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return }
        ctx.interpolationQuality = .high
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: cols, height: rows))
        guard let small = ctx.makeImage() else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.imageInterpolation = .none
        NSImage(cgImage: small, size: area.size)
            .draw(in: area, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
    }

    private func strokePolyline(width: CGFloat, alpha: CGFloat, cap: NSBezierPath.LineCapStyle) {
        guard points.count > 1 else { return }
        color.withAlphaComponent(alpha).setStroke()
        let p = NSBezierPath()
        p.move(to: points[0])
        for pt in points.dropFirst() { p.line(to: pt) }
        p.lineWidth = width
        p.lineCapStyle = cap
        p.lineJoinStyle = .round
        p.stroke()
    }

    private func drawArrow() {
        let dx = end.x - start.x, dy = end.y - start.y
        let len = hypot(dx, dy)
        guard len > 1 else { return }
        let angle = atan2(dy, dx)
        let headLen = max(12, width * 4.5)
        let spread = CGFloat.pi / 6
        let base = CGPoint(x: end.x - cos(angle) * headLen * 0.8, y: end.y - sin(angle) * headLen * 0.8)

        let shaft = NSBezierPath()
        shaft.move(to: start)
        shaft.line(to: base)
        shaft.lineWidth = width
        shaft.lineCapStyle = .round
        shaft.stroke()

        let head = NSBezierPath()
        head.move(to: end)
        head.line(to: CGPoint(x: end.x - cos(angle - spread) * headLen, y: end.y - sin(angle - spread) * headLen))
        head.line(to: CGPoint(x: end.x - cos(angle + spread) * headLen, y: end.y - sin(angle + spread) * headLen))
        head.close()
        head.fill()
    }
}
