import AppKit

/// Round colour swatch. The one in the tools column also shows a small corner marker,
/// like Lightshot's, to say that clicking it opens the palette.
final class SwatchButton: NSButton {
    var swatch = NSColor.red { didSet { needsDisplay = true } }
    var isPicked = false { didSet { needsDisplay = true } }
    var opensPalette = false

    override var intrinsicContentSize: NSSize { NSSize(width: 22, height: 22) }

    override func draw(_ dirtyRect: NSRect) {
        let inset: CGFloat = 5
        let dot = NSBezierPath(ovalIn: bounds.insetBy(dx: inset, dy: inset))
        swatch.setFill()
        dot.fill()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            Theme.NS.stroke.setStroke()
            dot.lineWidth = 1
            dot.stroke()
            if isPicked {
                Theme.NS.accent.setStroke()
                let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 1.5, dy: 1.5))
                ring.lineWidth = 2
                ring.stroke()
            }
            if opensPalette {
                // Small triangle in the bottom-right corner of the circle.
                let down: CGFloat = isFlipped ? 1 : -1
                let base = isFlipped ? bounds.maxY - 4 : bounds.minY + 4
                let right = bounds.maxX - 4
                let tri = NSBezierPath()
                tri.move(to: CGPoint(x: right, y: base))
                tri.line(to: CGPoint(x: right - 8, y: base))
                tri.line(to: CGPoint(x: right, y: base + down * -8))
                tri.close()
                NSColor.white.setFill()
                tri.fill()
                Theme.NS.secondary.setStroke()
                tri.lineWidth = 0.75
                tri.stroke()
            }
        }
    }
}

/// Toolbar button in the GuruHat style: soft icon chip, tinted capsule or solid accent capsule.
/// It draws its own icon and title, centred together.
final class ChipButton: NSButton {
    enum Style { case icon, tint, solid }
    var style = Style.icon { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let accent = Theme.NS.accent
            let shape = bounds.insetBy(dx: 1, dy: 1)
            let radius = style == .icon ? 9 : shape.height / 2
            var fill: NSColor?
            let colour: NSColor
            switch style {
            case .icon:
                colour = state == .on ? accent : Theme.NS.text
                if state == .on { fill = accent.withAlphaComponent(0.16) }
                else if isHighlighted { fill = Theme.NS.control }
            case .tint:
                colour = accent
                fill = accent.withAlphaComponent(isHighlighted ? 0.22 : 0.12)
            case .solid:
                colour = .white
                fill = accent.withAlphaComponent(isHighlighted ? 0.8 : 1)
            }
            if let fill {
                fill.setFill()
                NSBezierPath(roundedRect: shape, xRadius: radius, yRadius: radius).fill()
            }

            let icon = image?.withSymbolConfiguration(.init(pointSize: 14, weight: .semibold))
            let label = title.isEmpty ? nil : NSAttributedString(string: title, attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: colour])
            let gap: CGFloat = icon != nil && label != nil ? 6 : 0
            let total = (icon?.size.width ?? 0) + gap + (label?.size().width ?? 0)
            var x = ((bounds.width - total) / 2).rounded()
            if let icon {
                let tinted = NSImage(size: icon.size, flipped: false) { r in
                    icon.draw(in: r)
                    colour.set()
                    r.fill(using: .sourceAtop)
                    return true
                }
                tinted.draw(in: CGRect(x: x, y: ((bounds.height - icon.size.height) / 2).rounded(),
                                       width: icon.size.width, height: icon.size.height),
                            from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                x += icon.size.width + gap
            }
            if let label {
                label.draw(at: CGPoint(x: x, y: ((bounds.height - label.size().height) / 2).rounded()))
            }
        }
    }

    /// Re-applies colours after the selection changes.
    func refresh() { needsDisplay = true }
}

/// Lightshot-style floating panels in the GuruHat style, as three separate cards:
/// the drawing tools in a column beside the selection, a box holding all the colours,
/// and an action bar under the selection with Undo, Copy, Save and Close kept apart.
final class ToolbarSet: NSObject {
    private weak var overlay: OverlayView?
    private let tools = CardView()
    private let colors = CardView()
    private let actions = CardView()
    private var toolButtons: [Tool: ChipButton] = [:]
    private var swatches: [SwatchButton] = []
    private let colorButton = SwatchButton()
    private var cutoutButton: ChipButton?
    private let zoomCard = CardView()
    private let aspectCard = CardView()
    private var aspectButton: ChipButton?
    private var aspectChips: [AspectRatio: ChipButton] = [:]
    private var aspectOpen = false {
        didSet {
            if aspectOpen { paletteOpen = false }
            aspectCard.isHidden = isHidden || !aspectOpen
            updateZoomCard()
            reposition()
        }
    }
    private let zoomLabel = NSTextField(labelWithString: "2.0x")
    private let prefs = Preferences.shared
    private var hasColor = true
    private var hasActions = true
    private var paletteOpen = false { didSet { if paletteOpen { aspectOpen = false }; colors.isHidden = isHidden || !hasColor || !paletteOpen; updateZoomCard(); reposition() } }
    private var lastLayout: (selection: CGRect, bounds: CGRect)?

    private static let palette: [NSColor] = [.systemRed, .systemOrange, .systemYellow, .systemGreen,
                                             .systemBlue, .systemPurple, .black, .white]

    var isHidden = false {
        didSet {
            tools.isHidden = isHidden
            actions.isHidden = isHidden || !hasActions
            colors.isHidden = isHidden || !hasColor || !paletteOpen
            updateZoomCard()
            if isHidden { paletteOpen = false; aspectOpen = false }
        }
    }

    init(overlay: OverlayView) {
        self.overlay = overlay
        super.init()
        buildTools()
        buildColors()
        buildActions()
        buildZoom()
        buildAspectCard()
        sync()
    }

    func attach(to view: NSView) {
        [tools, colors, actions, zoomCard, aspectCard].forEach { view.addSubview($0) }
        colors.isHidden = true
        zoomCard.isHidden = true
        aspectCard.isHidden = true
    }

    // MARK: Building

    private func buildTools() {
        var views: [NSView] = []
        for tool in Tool.allCases where prefs.isShown(tool.toolbarItem) {
            let b = chip(tool.symbol, tool.title, #selector(toolTapped(_:)), width: 29)
            b.setButtonType(.pushOnPushOff)
            b.tag = tool.rawValue
            toolButtons[tool] = b
            views.append(b)
        }
        hasColor = prefs.isShown(.color)
        if hasColor {
            colorButton.isBordered = false
            colorButton.title = ""
            colorButton.opensPalette = true
            colorButton.target = self
            colorButton.action = #selector(paletteTapped)
            colorButton.toolTip = "Colour"
            sized(colorButton, 29, 30)
            views.append(colorButton)
        }
        if prefs.isShown(.aspect) {
            let b = chip(ToolbarItem.aspect.symbol, "Aspect ratio for Instagram, X… (scroll to resize)",
                         #selector(aspectTapped), width: 29)
            aspectButton = b
            views.append(b)
        }
        fill(tools, with: views, vertical: true)
    }

    /// Pop-out list of shapes: Custom (free selection), 1:1, 4:5, 3:4, 9:16, 16:9.
    private func buildAspectCard() {
        guard aspectButton != nil else { return }
        var chips: [NSView] = []
        for a in AspectRatio.allCases {
            let b = ChipButton()
            b.title = a.title
            b.imagePosition = .noImage
            b.isBordered = false
            b.tag = a.rawValue
            b.target = self
            b.action = #selector(aspectChosen(_:))
            b.toolTip = a == .custom ? "Free-form selection" : "Lock the selection to \(a.title); scroll to resize"
            sized(b, 64, 27)
            aspectChips[a] = b
            chips.append(b)
        }
        fill(aspectCard, with: chips, vertical: true)
    }

    private func buildColors() {
        var cells: [SwatchButton] = []
        for (i, c) in Self.palette.enumerated() {
            let s = SwatchButton()
            s.swatch = c
            s.isBordered = false
            s.title = ""
            s.tag = i
            s.target = self
            s.action = #selector(colorTapped(_:))
            s.toolTip = "Colour"
            sized(s, 24, 24)
            swatches.append(s)
            cells.append(s)
        }
        let rows = stride(from: 0, to: cells.count, by: 2).map { Array(cells[$0..<min($0 + 2, cells.count)]) }
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 2
        grid.columnSpacing = 2
        colors.addSubview(grid)
        grid.translatesAutoresizingMaskIntoConstraints = true
        let size = grid.fittingSize
        colors.setFrameSize(CGSize(width: size.width + 12, height: size.height + 12))
        grid.frame = CGRect(x: 6, y: 6, width: size.width, height: size.height)
        colors.radius = 14
    }

    private func buildActions() {
        var views: [NSView] = []
        for item in ToolbarItem.actions where prefs.isShown(item) {
            let view: NSView
            switch item {
            case .undo:
                view = chip(item.symbol, "Undo (⌘Z)", #selector(undoTapped), width: 29, height: 27)
            case .cutOut:
                let cutout = chip(item.symbol, "Remove the background around the main subject (on-device Apple Vision)",
                                  #selector(cutoutTapped), title: "Cut out", width: 96, height: 27)
                cutout.setButtonType(.pushOnPushOff)
                cutoutButton = cutout
                view = cutout
            case .copy:
                view = chip(item.symbol, "Copy to clipboard (⌘C)", #selector(copyTapped), title: "Copy", width: 72, height: 27, style: .tint)
            case .save:
                view = chip(item.symbol, "Save with an AI-generated name (⌘S)", #selector(saveTapped), title: "Save", width: 72, height: 27, style: .solid)
            default:
                view = chip(item.symbol, "Close (Esc)", #selector(closeTapped), width: 29, height: 27)
            }
            if !views.isEmpty { views.append(separator(horizontal: false)) }
            views.append(view)
        }
        hasActions = !views.isEmpty
        if hasActions { fill(actions, with: views, vertical: false) }
    }

    /// The "2.0x" pill that appears while the magnifier tool is selected.
    private func buildZoom() {
        guard toolButtons[.magnifier] != nil else { return }
        let icon = NSImageView(image: NSImage(systemSymbolName: "plus.magnifyingglass", accessibilityDescription: "Zoom") ?? NSImage())
        icon.contentTintColor = Theme.NS.accent
        icon.symbolConfiguration = .init(pointSize: 14, weight: .semibold)
        sized(icon, 22, 26)
        let minus = chip("minus", "Less zoom", #selector(zoomOutTapped), width: 26, height: 26)
        let plus = chip("plus", "More zoom", #selector(zoomInTapped), width: 26, height: 26)
        zoomLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        zoomLabel.textColor = Theme.NS.text
        zoomLabel.alignment = .center
        sized(zoomLabel, 38, 20)
        fill(zoomCard, with: [icon, minus, zoomLabel, plus], vertical: false)
    }

    private func fill(_ card: CardView, with views: [NSView], vertical: Bool) {
        card.radius = 14
        let stack = NSStackView(views: views)
        stack.orientation = vertical ? .vertical : .horizontal
        stack.spacing = vertical ? 3 : 8
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 6)
        stack.translatesAutoresizingMaskIntoConstraints = true
        stack.autoresizingMask = [.width, .height]
        card.addSubview(stack)
        stack.layoutSubtreeIfNeeded()
        card.setFrameSize(stack.fittingSize)
        stack.frame = card.bounds
    }

    private func sized(_ v: NSView, _ w: CGFloat, _ h: CGFloat) {
        v.translatesAutoresizingMaskIntoConstraints = false
        v.widthAnchor.constraint(equalToConstant: w).isActive = true
        v.heightAnchor.constraint(equalToConstant: h).isActive = true
    }

    private func separator(horizontal: Bool) -> NSView {
        let box = NSBox()
        box.boxType = .separator
        if horizontal { sized(box, 22, 1) } else { sized(box, 1, 20) }
        return box
    }

    private func chip(_ symbol: String, _ tip: String, _ sel: Selector, title: String = "", width: CGFloat,
                      height: CGFloat = 30, style: ChipButton.Style = .icon) -> ChipButton {
        let b = ChipButton()
        b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
        b.title = title
        b.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        b.isBordered = false
        b.toolTip = tip
        b.target = self
        b.action = sel
        b.style = style
        sized(b, width, height)
        return b
    }

    // MARK: State

    func sync() {
        guard let overlay else { return }
        for (tool, b) in toolButtons {
            b.state = tool == overlay.tool ? .on : .off
            b.refresh()
        }
        for s in swatches { s.isPicked = s.swatch == overlay.color }
        colorButton.swatch = overlay.color
        cutoutButton?.state = overlay.cutoutActive ? .on : .off
        cutoutButton?.refresh()
        zoomLabel.stringValue = String(format: "%.1fx", overlay.magnifierZoom)
        aspectButton?.state = overlay.aspect == .custom ? .off : .on
        aspectButton?.refresh()
        for (a, b) in aspectChips {
            b.state = a == overlay.aspect ? .on : .off
            b.refresh()
        }
        updateZoomCard()
    }

    private func updateZoomCard() {
        let show = !isHidden && !paletteOpen && !aspectOpen && overlay?.tool == .magnifier && toolButtons[.magnifier] != nil
        zoomCard.isHidden = !show
        if show { reposition() }
    }

    // MARK: Layout

    /// Tools in a column beside the selection, colours in a box under them, actions under the selection.
    func position(selection: CGRect, in bounds: CGRect) {
        let margin: CGFloat = 8, edge: CGFloat = 4

        // Actions bar: under the selection, right-aligned; above it, or inside, when there is no room.
        lastLayout = (selection, bounds)
        let a = actions.frame.size
        var ay = selection.maxY + margin
        if ay + a.height > bounds.maxY - edge {
            ay = selection.minY - a.height - margin
            if ay < edge { ay = max(edge, selection.maxY - a.height - margin) }
        }
        let ax = min(max(selection.maxX - a.width, margin), bounds.maxX - a.width - margin)
        if hasActions { actions.setFrameOrigin(CGPoint(x: ax, y: ay)) }

        // Tools column: right of the selection, else left, else inside its right edge.
        let t = tools.frame.size
        var tx = selection.maxX + margin
        var outward: CGFloat = 1
        if tx + t.width > bounds.maxX - edge {
            tx = selection.minX - t.width - margin
            outward = -1
            if tx < edge { tx = selection.maxX - t.width - margin; outward = 0 }
        }
        // Bottom edge level with the selection's bottom corner, like Lightshot.
        let ty = min(max(selection.maxY - t.height, edge), max(edge, bounds.maxY - t.height - edge))
        tools.setFrameOrigin(CGPoint(x: tx, y: ty))

        // Pop-outs (colour palette, zoom pill): beside the tools, level with the button that opened them.
        func popOut(_ card: CardView, level button: NSView?) {
            guard let button, button.window != nil else { return }
            let c = card.frame.size
            let anchor = button.convert(button.bounds, to: tools.superview)
            var cx = outward >= 0 ? tools.frame.maxX + margin : tools.frame.minX - margin - c.width
            if cx + c.width > bounds.maxX - edge { cx = tools.frame.minX - margin - c.width }
            if cx < edge { cx = tools.frame.maxX + margin }
            var cy = anchor.midY - c.height / 2
            cy = min(max(cy, edge), bounds.maxY - c.height - edge)
            if hasActions, CGRect(x: cx, y: cy, width: c.width, height: c.height).insetBy(dx: -margin, dy: -margin).intersects(actions.frame) {
                cy = max(edge, actions.frame.minY - margin - c.height)
            }
            card.setFrameOrigin(CGPoint(x: cx, y: cy))
        }
        if hasColor { popOut(colors, level: colorButton) }
        popOut(zoomCard, level: toolButtons[.magnifier])
        popOut(aspectCard, level: aspectButton)
    }

    private func reposition() {
        if let l = lastLayout { position(selection: l.selection, in: l.bounds) }
    }

    func openPalette() { paletteOpen = true }
    func openAspect() { aspectOpen = true }

    func closePalette() {
        if paletteOpen { paletteOpen = false }
        if aspectOpen { aspectOpen = false }
    }

    // MARK: Actions

    @objc private func aspectTapped() { aspectOpen.toggle() }

    @objc private func aspectChosen(_ b: NSButton) {
        aspectOpen = false
        if let a = AspectRatio(rawValue: b.tag) { overlay?.setAspect(a) }
    }

    @objc private func toolTapped(_ b: NSButton) {
        paletteOpen = false
        aspectOpen = false
        if let t = Tool(rawValue: b.tag) { overlay?.setTool(t) }
    }

    @objc private func paletteTapped() { paletteOpen.toggle() }

    @objc private func colorTapped(_ b: NSButton) {
        overlay?.setColor(Self.palette[b.tag])
        paletteOpen = false
    }
    @objc private func zoomInTapped() { overlay?.stepZoom(by: 0.5) }
    @objc private func zoomOutTapped() { overlay?.stepZoom(by: -0.5) }
    @objc private func cutoutTapped() { overlay?.toggleCutout() }
    @objc private func undoTapped() { overlay?.undo() }
    @objc private func copyTapped() { overlay?.perform(.copy) }
    @objc private func saveTapped() { overlay?.perform(.save) }
    @objc private func closeTapped() { overlay?.perform(.cancel) }
}
