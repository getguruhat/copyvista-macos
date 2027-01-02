import AppKit

enum OverlayAction { case cancel, copy, save }

@MainActor
protocol OverlayDelegate: AnyObject {
    func overlayDidBeginSelecting(_ view: OverlayView)
    func overlay(_ view: OverlayView, perform action: OverlayAction)
}

final class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private enum Handle: CaseIterable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

    func point(in r: CGRect) -> CGPoint {
        switch self {
        case .topLeft: return CGPoint(x: r.minX, y: r.minY)
        case .top: return CGPoint(x: r.midX, y: r.minY)
        case .topRight: return CGPoint(x: r.maxX, y: r.minY)
        case .right: return CGPoint(x: r.maxX, y: r.midY)
        case .bottomRight: return CGPoint(x: r.maxX, y: r.maxY)
        case .bottom: return CGPoint(x: r.midX, y: r.maxY)
        case .bottomLeft: return CGPoint(x: r.minX, y: r.maxY)
        case .left: return CGPoint(x: r.minX, y: r.midY)
        }
    }

    var movesLeft: Bool { self == .topLeft || self == .left || self == .bottomLeft }
    var movesRight: Bool { self == .topRight || self == .right || self == .bottomRight }
    var movesTop: Bool { self == .topLeft || self == .top || self == .topRight }
    var movesBottom: Bool { self == .bottomLeft || self == .bottom || self == .bottomRight }
}

private enum Drag {
    case none
    case selecting(anchor: CGPoint)
    case moving(from: CGPoint, original: CGRect)
    case resizing(Handle, original: CGRect)
    case drawing
}

/// Full-screen frozen snapshot with a selection rectangle, annotation canvas and toolbar.
final class OverlayView: NSView, NSTextFieldDelegate {
    enum Phase { case idle, selecting, editing }

    let snapshot: CGImage
    let scale: CGFloat
    weak var delegate: OverlayDelegate?
    var idleHint = "Drag to select an area  ·  Esc to cancel"

    private(set) var phase = Phase.idle
    private(set) var selection = CGRect.zero
    private(set) var tool = Tool.move
    private(set) var color = NSColor.systemRed
    private(set) var lineWidth: CGFloat = 4
    private(set) var magnifierZoom: CGFloat = 2
    private(set) var aspect = Preferences.shared.isShown(.aspect) ? Preferences.shared.aspectRatio : .custom

    private var annotations: [Annotation] = []
    private var current: Annotation?
    private var drag = Drag.none
    private var toolbar: ToolbarSet?
    private var textField: NSTextField?
    private var textAnnotation: Annotation?
    /// The selection with its background removed (transparent), while "Cut out" is on.
    private var cutout: CGImage?
    private var cutoutRect = CGRect.zero
    private var cutoutBusy = false
    private var notice: String?
    var cutoutActive: Bool { cutout != nil }
    private var scrollAccum: CGFloat = 0
    private var widthHUDPoint: CGPoint?
    private var hudWork: DispatchWorkItem?

    init(frame: NSRect, snapshot: CGImage, scale: CGFloat) {
        self.snapshot = snapshot
        self.scale = scale
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        NSImage(cgImage: snapshot, size: bounds.size)
            .draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)

        if phase == .idle {
            NSColor.black.withAlphaComponent(0.25).setFill()
            NSBezierPath(rect: bounds).fill()
            drawPill(aspect.ratio == nil ? idleHint : "\(idleHint)  ·  \(aspect.title) locked", center: CGPoint(x: bounds.midX, y: 60))
            return
        }

        let dim = NSBezierPath(rect: bounds)
        dim.appendRect(selection)
        dim.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.5).setFill()
        dim.fill()

        if let cutout {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: selection).addClip()
            drawChecker(in: selection)
            NSImage(cgImage: cutout, size: cutoutRect.size)
                .draw(in: cutoutRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
        }

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: selection).addClip()
        annotations.forEach { $0.draw(in: annotations) }
        current?.draw(in: annotations)
        if let c = current, c.kind == .magnifier || c.kind == .pixelate {
            let outline = NSBezierPath(rect: c.rect)
            outline.setLineDash([5, 4], count: 2, phase: 0)
            outline.lineWidth = 1.5
            NSColor.white.setStroke()
            outline.stroke()
        }
        NSGraphicsContext.restoreGraphicsState()

        let accent = NSColor(calibratedRed: 0.25, green: 0.6, blue: 1, alpha: 1)
        accent.setStroke()
        let border = NSBezierPath(rect: selection.insetBy(dx: -0.5, dy: -0.5))
        border.lineWidth = 1
        border.stroke()

        for h in Handle.allCases {
            let p = h.point(in: selection)
            let r = CGRect(x: p.x - 3.5, y: p.y - 3.5, width: 7, height: 7)
            NSColor.white.setFill()
            NSBezierPath(rect: r).fill()
            let o = NSBezierPath(rect: r)
            o.lineWidth = 1
            o.stroke()
        }

        if let notice { drawPill(notice, center: CGPoint(x: selection.midX, y: selection.midY)) }

        if let p = widthHUDPoint {
            NSColor.black.withAlphaComponent(0.65).setFill()
            NSBezierPath(ovalIn: CGRect(x: p.x - 26, y: p.y - 26, width: 52, height: 52)).fill()
            let d = max(lineWidth, 2)
            color.setFill()
            NSBezierPath(ovalIn: CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)).fill()
            drawPill("\(Int(lineWidth))", center: CGPoint(x: p.x, y: p.y + 42))
        }

        var label = "\(Int(selection.width * scale)) × \(Int(selection.height * scale))"
        if aspect.ratio != nil { label += "  ·  \(aspect.title)" }
        let above = selection.minY > 34
        drawPill(label, center: CGPoint(x: selection.minX + 40, y: above ? selection.minY - 16 : selection.minY + 16))
    }

    /// Light grey and white squares behind a cut-out, so the transparent parts show.
    private func drawChecker(in rect: CGRect) {
        let size: CGFloat = 10
        NSColor.white.setFill()
        NSBezierPath(rect: rect).fill()
        NSColor(white: 0.86, alpha: 1).setFill()
        var row = 0
        var y = rect.minY
        while y < rect.maxY {
            var x = rect.minX + (row % 2 == 0 ? 0 : size)
            while x < rect.maxX {
                NSBezierPath(rect: CGRect(x: x, y: y, width: size, height: size)).fill()
                x += size * 2
            }
            y += size
            row += 1
        }
    }

    private func drawPill(_ text: String, center: CGPoint) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let str = NSAttributedString(string: text, attributes: attrs)
        let size = str.size()
        let rect = CGRect(x: center.x - size.width / 2 - 8, y: center.y - size.height / 2 - 3,
                          width: size.width + 16, height: size.height + 6)
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
        str.draw(at: CGPoint(x: rect.minX + 8, y: rect.minY + 3))
    }

    // MARK: - Mouse

    private func point(for event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: min(max(p.x, 0), bounds.maxX), y: min(max(p.y, 0), bounds.maxY))
    }

    private func handle(at p: CGPoint) -> Handle? {
        Handle.allCases.first { hypot($0.point(in: selection).x - p.x, $0.point(in: selection).y - p.y) <= 8 }
    }

    override func mouseDown(with event: NSEvent) {
        let p = point(for: event)
        commitText()
        toolbar?.closePalette()
        switch phase {
        case .idle:
            beginSelection(at: p)
        case .editing:
            if let h = handle(at: p) {
                cutout = nil
                toolbar?.sync()
                drag = .resizing(h, original: selection)
                return
            }
            if tool == .move {
                if selection.contains(p) {
                    cutout = nil
                    toolbar?.sync()
                    drag = .moving(from: p, original: selection)
                } else {
                    cutout = nil
                    annotations.removeAll()
                    beginSelection(at: p)
                }
            } else if selection.contains(p) {
                if tool == .text {
                    startTextEntry(at: p)
                } else if let kind = tool.annotationKind {
                    let a = Annotation(kind: kind, color: color, width: lineWidth, start: p)
                    a.points = [p]
                    if kind == .magnifier || kind == .pixelate {
                        a.source = snapshot
                        a.pixelScale = scale
                        a.zoom = magnifierZoom
                    }
                    current = a
                    drag = .drawing
                }
            }
        case .selecting:
            break
        }
    }

    private func beginSelection(at p: CGPoint) {
        phase = .selecting
        drag = .selecting(anchor: p)
        selection = CGRect(origin: p, size: .zero)
        toolbar?.isHidden = true
        delegate?.overlayDidBeginSelecting(self)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let p = point(for: event)
        let shift = event.modifierFlags.contains(.shift)
        switch drag {
        case .none:
            break
        case .selecting(let anchor):
            if let r = aspect.ratio {
                selection = lockedRect(anchor: anchor, toward: p, ratio: r)
            } else {
                selection = CGRect(x: min(anchor.x, p.x), y: min(anchor.y, p.y),
                                   width: abs(p.x - anchor.x), height: abs(p.y - anchor.y))
            }
        case .moving(let from, let original):
            var r = original.offsetBy(dx: p.x - from.x, dy: p.y - from.y)
            r.origin.x = min(max(r.origin.x, 0), bounds.maxX - r.width)
            r.origin.y = min(max(r.origin.y, 0), bounds.maxY - r.height)
            selection = r
            positionToolbar()
        case .resizing(let h, let original):
            if let r = aspect.ratio {
                if (h.movesLeft || h.movesRight) && (h.movesTop || h.movesBottom) {
                    let anchor = CGPoint(x: h.movesLeft ? original.maxX : original.minX,
                                         y: h.movesTop ? original.maxY : original.minY)
                    selection = lockedRect(anchor: anchor, toward: p, ratio: r)
                } else {
                    selection = lockedEdgeRect(h, original: original, to: p, ratio: r)
                }
                positionToolbar()
                break
            }
            var minX = original.minX, maxX = original.maxX, minY = original.minY, maxY = original.maxY
            if h.movesLeft { minX = p.x }
            if h.movesRight { maxX = p.x }
            if h.movesTop { minY = p.y }
            if h.movesBottom { maxY = p.y }
            selection = CGRect(x: min(minX, maxX), y: min(minY, maxY), width: abs(maxX - minX), height: abs(maxY - minY))
            positionToolbar()
        case .drawing:
            guard let a = current else { break }
            let q = CGPoint(x: min(max(p.x, selection.minX), selection.maxX),
                            y: min(max(p.y, selection.minY), selection.maxY))
            switch a.kind {
            case .pen, .marker:
                a.points.append(q)
            case .rect, .ellipse, .magnifier, .pixelate:
                a.end = shift ? squared(from: a.start, to: q) : q
            case .line, .arrow:
                a.end = shift ? snapped(from: a.start, to: q) : q
            case .text:
                break
            }
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        switch drag {
        case .selecting:
            if selection.width < 5 || selection.height < 5 {
                phase = .idle
                selection = .zero
            } else {
                enterEditing()
            }
        case .moving, .resizing:
            positionToolbar()
        case .drawing:
            if let a = current {
                let meaningful = (a.kind == .pen || a.kind == .marker) ? a.points.count > 1
                    : hypot(a.end.x - a.start.x, a.end.y - a.start.y) > (a.kind == .magnifier || a.kind == .pixelate ? 8 : 2)
                if meaningful { annotations.append(a) }
            }
            current = nil
        case .none:
            break
        }
        drag = .none
        needsDisplay = true
    }

    // MARK: - Aspect ratio

    /// A rectangle anchored at `anchor`, stretched toward `p`, locked to `r` (width / height) and kept on screen.
    private func lockedRect(anchor: CGPoint, toward p: CGPoint, ratio r: CGFloat) -> CGRect {
        let dx: CGFloat = p.x >= anchor.x ? 1 : -1
        let dy: CGFloat = p.y >= anchor.y ? 1 : -1
        let availW = dx > 0 ? bounds.maxX - anchor.x : anchor.x
        let availH = dy > 0 ? bounds.maxY - anchor.y : anchor.y
        let w = min(max(abs(p.x - anchor.x), abs(p.y - anchor.y) * r), availW, availH * r)
        let h = w / r
        return CGRect(x: dx > 0 ? anchor.x : anchor.x - w, y: dy > 0 ? anchor.y : anchor.y - h, width: w, height: h)
    }

    /// Dragging a side handle: that side follows the mouse, the other axis grows around the middle.
    private func lockedEdgeRect(_ h: Handle, original o: CGRect, to p: CGPoint, ratio r: CGFloat) -> CGRect {
        if h == .left || h == .right {
            let ax = h == .right ? o.minX : o.maxX
            let avail = h == .right ? bounds.maxX - ax : ax
            let maxH = 2 * min(o.midY, bounds.maxY - o.midY)
            let w = min(abs(p.x - ax), avail, maxH * r)
            let ht = w / r
            return CGRect(x: h == .right ? ax : ax - w, y: o.midY - ht / 2, width: w, height: ht)
        }
        let ay = h == .bottom ? o.minY : o.maxY
        let avail = h == .bottom ? bounds.maxY - ay : ay
        let maxW = 2 * min(o.midX, bounds.maxX - o.midX)
        let ht = min(abs(p.y - ay), avail, maxW / r)
        let w = ht * r
        return CGRect(x: o.midX - w / 2, y: h == .bottom ? ay : ay - ht, width: w, height: ht)
    }

    /// Sets the selection to `width` wide at ratio `r` around `center`, sliding it back on screen if needed.
    private func setLocked(center: CGPoint, width: CGFloat, ratio r: CGFloat) {
        let w = max(20, min(width, bounds.width, bounds.height * r))
        let h = w / r
        let x = min(max(center.x - w / 2, 0), bounds.maxX - w)
        let y = min(max(center.y - h / 2, 0), bounds.maxY - h)
        selection = CGRect(x: x, y: y, width: w, height: h)
        positionToolbar()
        needsDisplay = true
    }

    /// Picks a shape for the selection; an existing selection is fitted into it, keeping its centre.
    func setAspect(_ a: AspectRatio) {
        aspect = a
        Preferences.shared.aspectRatio = a
        toolbar?.sync()
        guard phase == .editing, let r = a.ratio else { needsDisplay = true; return }
        cutout = nil
        let width = min(selection.width, selection.height * r)
        setLocked(center: CGPoint(x: selection.midX, y: selection.midY), width: width, ratio: r)
    }

    /// Grows or shrinks the locked selection around its centre.
    private func scaleSelection(by factor: CGFloat) {
        guard let r = aspect.ratio else { return }
        cutout = nil
        toolbar?.sync()
        setLocked(center: CGPoint(x: selection.midX, y: selection.midY), width: selection.width * factor, ratio: r)
    }

    private func squared(from a: CGPoint, to b: CGPoint) -> CGPoint {
        let side = max(abs(b.x - a.x), abs(b.y - a.y))
        return CGPoint(x: a.x + (b.x >= a.x ? side : -side), y: a.y + (b.y >= a.y ? side : -side))
    }

    private func snapped(from a: CGPoint, to b: CGPoint) -> CGPoint {
        let dx = b.x - a.x, dy = b.y - a.y
        let len = hypot(dx, dy)
        let step = CGFloat.pi / 4
        let angle = (atan2(dy, dx) / step).rounded() * step
        return CGPoint(x: a.x + cos(angle) * len, y: a.y + sin(angle) * len)
    }

    // MARK: - Editing state

    private func enterEditing() {
        phase = .editing
        if toolbar == nil {
            let t = ToolbarSet(overlay: self)
            t.attach(to: self)
            toolbar = t
        }
        toolbar?.isHidden = false
        toolbar?.sync()
        positionToolbar()
    }

    private func positionToolbar() {
        toolbar?.position(selection: selection, in: bounds)
    }

    func debugAddMagnifier(_ area: CGRect) {
        let a = Annotation(kind: .magnifier, color: color, width: lineWidth, start: area.origin)
        a.end = CGPoint(x: area.maxX, y: area.maxY)
        a.source = snapshot
        a.pixelScale = scale
        a.zoom = magnifierZoom
        annotations.append(a)
        needsDisplay = true
    }

    func debugAddPixelate(_ area: CGRect) {
        let a = Annotation(kind: .pixelate, color: color, width: lineWidth, start: area.origin)
        a.end = CGPoint(x: area.maxX, y: area.maxY)
        a.source = snapshot
        a.pixelScale = scale
        annotations.append(a)
        needsDisplay = true
    }

    func debugAddShape(_ kind: Annotation.Kind, _ area: CGRect) {
        let a = Annotation(kind: kind, color: color, width: lineWidth, start: area.origin)
        a.end = CGPoint(x: area.origin.x + area.size.width, y: area.origin.y + area.size.height)
        annotations.append(a)
        needsDisplay = true
    }

    func debugOpenPalette() { toolbar?.openPalette() }
    func debugOpenAspect() { toolbar?.openAspect() }

    /// For previews and tests: jump straight to editing a selection.
    func debugSelect(_ rect: CGRect) {
        selection = rect
        enterEditing()
        needsDisplay = true
    }

    func setTool(_ t: Tool) {
        commitText()
        tool = t
        toolbar?.sync()
    }

    func setColor(_ c: NSColor) {
        color = c
        textField?.textColor = c
        toolbar?.sync()
    }

    /// Zoom factor for new magnifier insets, 1.5x to 6x.
    func stepZoom(by delta: CGFloat) {
        magnifierZoom = min(6, max(1.5, magnifierZoom + delta))
        toolbar?.sync()
    }

    /// Scroll wheel (or [ and ]) makes strokes and text thicker or thinner, like Lightshot.
    func adjustWidth(by steps: Int, at point: CGPoint? = nil) {
        lineWidth = min(16, max(1, lineWidth + CGFloat(steps)))
        current?.width = lineWidth
        widthHUDPoint = point ?? CGPoint(x: selection.midX, y: selection.midY)
        hudWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.widthHUDPoint = nil
            self?.needsDisplay = true
        }
        hudWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        guard phase == .editing else { return }
        var delta = event.scrollingDeltaY
        if aspect.ratio != nil, tool == .move || event.modifierFlags.contains(.option) {
            // With a locked shape the wheel resizes the selection (⌥ + wheel does it while drawing).
            if event.isDirectionInvertedFromDevice { delta = -delta }
            scaleSelection(by: exp(delta * (event.hasPreciseScrollingDeltas ? 0.004 : 0.03)))
            return
        }
        guard tool != .move else { return }
        if event.hasPreciseScrollingDeltas { delta *= 0.08 }
        if event.isDirectionInvertedFromDevice { delta = -delta }
        scrollAccum += delta
        let steps = Int(scrollAccum)
        guard steps != 0 else { return }
        scrollAccum -= CGFloat(steps)
        adjustWidth(by: steps, at: convert(event.locationInWindow, from: nil))
    }

    /// Removes the background around the main subject in the selection (or puts it back).
    func toggleCutout() {
        commitText()
        if cutout != nil {
            cutout = nil
            toolbar?.sync()
            needsDisplay = true
            return
        }
        guard phase == .editing, !cutoutBusy, let crop = renderImage(annotated: false) else { return }
        let rect = selection.integral.intersection(bounds)
        cutoutBusy = true
        show("Removing background…", for: nil)
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) { BackgroundRemover.remove(crop) }.value
            cutoutBusy = false
            if let result, rect == selection.integral.intersection(bounds) {
                cutout = result
                cutoutRect = rect
                notice = nil
            } else if result == nil {
                show("No subject found", for: 1.6)
            } else {
                notice = nil
            }
            toolbar?.sync()
            needsDisplay = true
        }
    }

    private func show(_ text: String, for seconds: TimeInterval?) {
        notice = text
        needsDisplay = true
        guard let seconds else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            if self?.notice == text { self?.notice = nil; self?.needsDisplay = true }
        }
    }

    func undo() {
        if textField != nil { cancelText(); return }
        if annotations.isEmpty, cutout != nil { toggleCutout(); return }
        _ = annotations.popLast()
        needsDisplay = true
    }

    func perform(_ action: OverlayAction) {
        commitText()
        delegate?.overlay(self, perform: action)
    }

    // MARK: - Text tool

    private func startTextEntry(at p: CGPoint) {
        let a = Annotation(kind: .text, color: color, width: lineWidth, start: p)
        let font = a.font
        let height = ceil(font.ascender - font.descender + font.leading) + 2
        let field = NSTextField(frame: CGRect(x: p.x - 2, y: p.y, width: max(120, selection.maxX - p.x + 2), height: height))
        field.font = font
        field.textColor = color
        field.drawsBackground = false
        field.isBordered = false
        field.isBezeled = false
        field.focusRingType = .none
        field.delegate = self
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.wantsLayer = true
        field.layer?.borderColor = NSColor.white.withAlphaComponent(0.6).cgColor
        field.layer?.borderWidth = 1
        addSubview(field)
        textField = field
        textAnnotation = a
        window?.makeFirstResponder(field)
    }

    func commitText() {
        guard let field = textField, let a = textAnnotation else { return }
        textField = nil
        textAnnotation = nil
        a.text = field.stringValue
        field.removeFromSuperview()
        if !a.text.trimmingCharacters(in: .whitespaces).isEmpty { annotations.append(a) }
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    private func cancelText() {
        guard let field = textField else { return }
        textField = nil
        textAnnotation = nil
        field.removeFromSuperview()
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commitText()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelText()
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        commitText()
    }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // esc
            perform(.cancel)
        } else if phase == .editing, event.charactersIgnoringModifiers == "]" {
            adjustWidth(by: 1)
        } else if phase == .editing, event.charactersIgnoringModifiers == "[" {
            adjustWidth(by: -1)
        } else {
            super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder is NSText { return super.performKeyEquivalent(with: event) }
        guard event.modifierFlags.contains(.command), phase == .editing else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers {
        case "c": perform(.copy)
        case "s": perform(.save)
        case "z": undo()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    // MARK: - Rendering

    /// Renders the selected region at native pixel resolution.
    func renderImage(annotated: Bool) -> CGImage? {
        guard let (ctx, sel) = renderSelection(cutOut: annotated) else { return nil }
        if annotated {
            flipToViewPoints(ctx, sel)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            annotations.forEach { $0.draw(in: annotations) }
            NSGraphicsContext.restoreGraphicsState()
        }
        return ctx.makeImage()
    }

    /// The only picture naming and the search index may read: no annotations to get in the way of text
    /// recognition, and nothing the saved picture hides by pixelating or cutting out. Pixelated areas are
    /// painted solid, because text recognition can sometimes read through a mosaic.
    func renderReadable() -> CGImage? {
        guard let (ctx, sel) = renderSelection(cutOut: true) else { return nil }
        flipToViewPoints(ctx, sel)
        ctx.setShouldAntialias(false)
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        for area in Annotation.hiddenAreas(annotations) { ctx.fill(area.rect.insetBy(dx: -1, dy: -1)) }
        return ctx.makeImage()
    }

    /// A bitmap holding the selection: the screen, or the cut-out subject if `cutOut` and there is one.
    private func renderSelection(cutOut: Bool) -> (CGContext, CGRect)? {
        let sel = selection.integral.intersection(bounds)
        let pw = Int(sel.width * scale), ph = Int(sel.height * scale)
        guard pw > 0, ph > 0,
              let crop = snapshot.cropping(to: CGRect(x: sel.minX * scale, y: sel.minY * scale, width: CGFloat(pw), height: CGFloat(ph))),
              let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }

        if cutOut, let cutout, cutoutRect == sel {
            ctx.draw(cutout, in: CGRect(x: 0, y: 0, width: pw, height: ph))
        } else {
            ctx.draw(crop, in: CGRect(x: 0, y: 0, width: pw, height: ph))
        }
        return (ctx, sel)
    }

    private func flipToViewPoints(_ ctx: CGContext, _ sel: CGRect) {
        ctx.translateBy(x: 0, y: CGFloat(ctx.height))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.translateBy(x: -sel.minX, y: -sel.minY)
    }
}
