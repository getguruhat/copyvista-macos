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

    /// Magnifier only: where the zoomed copy is drawn.
    var inset: CGRect {
        CGRect(x: rect.midX - rect.width * zoom / 2, y: rect.midY - rect.height * zoom / 2,
               width: rect.width * zoom, height: rect.height * zoom)
    }

    /// Every area whose content the pixelate tool hid, each with the stroke width that sets its block size.
    static func hiddenAreas(_ annotations: [Annotation]) -> [(rect: CGRect, width: CGFloat)] {
        var areas: [(CGRect, CGFloat)] = []
        for (i, a) in annotations.enumerated() where a.kind == .pixelate {
            areas.append((a.rect, a.width))
            // Pixelating a magnified copy hides that detail from the picture, so hide it at its source too.
            for m in annotations[..<i] where m.kind == .magnifier {
                let seen = a.rect.intersection(m.inset)
                guard !seen.isEmpty else { continue }
                areas.append((CGRect(x: m.rect.midX + (seen.minX - m.inset.midX) / m.zoom,
                                     y: m.rect.midY + (seen.minY - m.inset.midY) / m.zoom,
                                     width: seen.width / m.zoom, height: seen.height / m.zoom), a.width))
            }
        }
        return areas
    }

    /// Draws into the current NSGraphicsContext (which must be flipped). `all` is the whole drawing, so a
    /// magnifier can leave out what was pixelated.
    func draw(in all: [Annotation]) {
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
            drawMagnifier(hidden: Annotation.hiddenAreas(all))
        case .pixelate:
            drawPixelate()
        case .text:
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            NSAttributedString(string: text, attributes: attrs).draw(at: start)
        }
    }

    /// The dragged rectangle is the area to magnify; the zoomed copy is drawn over it, centred, in a rounded frame.
    private func drawMagnifier(hidden: [(rect: CGRect, width: CGFloat)]) {
        let area = rect
        guard area.width > 2, area.height > 2, let source else { return }
        let inset = self.inset
        let pixels = CGRect(x: area.minX * pixelScale, y: area.minY * pixelScale,
                            width: area.width * pixelScale, height: area.height * pixelScale)
            .integral.intersection(CGRect(x: 0, y: 0, width: source.width, height: source.height))
        guard !pixels.isEmpty, let original = source.cropping(to: pixels),
              let crop = redacted(original, at: pixels, hidden: hidden) else { return }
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

    /// The magnifier copies from the screen snapshot, so pixelated areas are pixelated in the copy too.
    /// Nil (draw nothing) if that can't be done.
    private func redacted(_ crop: CGImage, at pixels: CGRect, hidden: [(rect: CGRect, width: CGFloat)]) -> CGImage? {
        let seen = CGRect(x: pixels.minX / pixelScale, y: pixels.minY / pixelScale,
                          width: pixels.width / pixelScale, height: pixels.height / pixelScale)
        let covers = hidden.filter { $0.rect.insetBy(dx: -1, dy: -1).intersects(seen) }
        guard !covers.isEmpty else { return crop }
        guard let ctx = CGContext(data: nil, width: crop.width, height: crop.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        ctx.translateBy(x: 0, y: CGFloat(crop.height))
        ctx.scaleBy(x: pixelScale, y: -pixelScale)
        ctx.translateBy(x: -seen.minX, y: -seen.minY)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        for cover in covers {
            let area = cover.rect.insetBy(dx: -1, dy: -1)
            let mosaic = Annotation(kind: .pixelate, color: color, width: cover.width, start: area.origin)
            mosaic.end = CGPoint(x: area.maxX, y: area.maxY)
            mosaic.source = source
            mosaic.pixelScale = pixelScale
            mosaic.drawPixelate()
        }
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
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
