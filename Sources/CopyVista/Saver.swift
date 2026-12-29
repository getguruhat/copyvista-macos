import AppKit

enum Saver {
    static func pngData(_ image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    static func copyToClipboard(_ image: CGImage) {
        guard let data = pngData(image) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(data, forType: .png)
    }

    static func timestampName() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Screenshot \(f.string(from: Date()))"
    }

    /// Strips characters that are awkward in file names and keeps the name a sensible length.
    static func sanitize(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.controlCharacters)
        var out = s.components(separatedBy: bad).joined(separator: " ")
        out = out.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        out = out.trimmingCharacters(in: CharacterSet(charactersIn: ". -"))
        if out.count > 70 { out = String(out.prefix(70)).trimmingCharacters(in: .whitespaces) }
        return out
    }

    static func write(png: Data, name: String, category: String?) throws -> URL {
        let prefs = Preferences.shared
        var dir = prefs.saveFolder
        if let category, prefs.sortByCategory {
            let c = sanitize(category)
            if !c.isEmpty { dir.appendPathComponent(c, isDirectory: true) }
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let base = sanitize(name).isEmpty ? timestampName() : sanitize(name)
        var url = dir.appendingPathComponent(base).appendingPathExtension("png")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(base) \(n)").appendingPathExtension("png")
            n += 1
        }
        try png.write(to: url, options: .atomic)
        return url
    }
}

/// Small floating message in the GuruHat card style (e.g. "Saved …").
@MainActor
final class Toast {
    static let shared = Toast()
    private var panel: NSPanel?
    private let card = CardView()
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var hideWork: DispatchWorkItem?

    func show(_ text: String, symbol: String = "checkmark.circle.fill", autoHide: TimeInterval? = 2.8) {
        if panel == nil {
            let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.level = .statusBar
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            card.radius = 18
            label.font = .systemFont(ofSize: 13, weight: .semibold)
            label.textColor = Theme.NS.text
            label.lineBreakMode = .byTruncatingMiddle
            icon.contentTintColor = Theme.NS.accent
            icon.symbolConfiguration = .init(pointSize: 16, weight: .semibold)
            card.addSubview(icon)
            card.addSubview(label)
            p.contentView = card
            panel = p
        }
        guard let panel else { return }
        hideWork?.cancel()
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        label.stringValue = text
        label.sizeToFit()
        let textWidth = min(label.frame.width, 480)
        let size = CGSize(width: textWidth + 16 + 22 + 10 + 16, height: 40)
        icon.frame = CGRect(x: 16, y: (size.height - 22) / 2, width: 22, height: 22)
        label.frame = CGRect(x: 16 + 22 + 10, y: (size.height - label.frame.height) / 2, width: textWidth, height: label.frame.height)
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        let vf = screen?.visibleFrame ?? .zero
        panel.setFrame(CGRect(x: vf.midX - size.width / 2, y: vf.maxY - size.height - 24, width: size.width, height: size.height), display: true)
        panel.alphaValue = 1
        panel.orderFrontRegardless()

        if let autoHide {
            let work = DispatchWorkItem { [weak self] in
                NSAnimationContext.runAnimationGroup({ $0.duration = 0.4; self?.panel?.animator().alphaValue = 0 },
                                                     completionHandler: { self?.panel?.orderOut(nil) })
            }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + autoHide, execute: work)
        }
    }
}
