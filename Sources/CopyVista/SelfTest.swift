import AppKit
import SwiftUI

/// `CopyVista --selftest [out.png]`: renders a fake screenshot with annotations, then
/// runs the AI naming pipeline on it. Lets you check naming without Screen Recording access.
enum SelfTest {
    /// `CopyVista --selftest-cutout in.png out.png`: runs the background remover and reports how much became transparent.
    static func cutout(input: String, output: String) {
        guard let source = ScreenshotIndex.loadImage(URL(fileURLWithPath: input)) else { print("can't read \(input)"); return }
        guard let result = BackgroundRemover.remove(source) else { print("No subject found"); return }
        try? Saver.pngData(result)?.write(to: URL(fileURLWithPath: output))
        var transparent = 0
        let rep = NSBitmapImageRep(cgImage: result)
        for y in stride(from: 0, to: rep.pixelsHigh, by: 4) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 4) where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 1) < 0.1 { transparent += 1 }
        }
        let total = (rep.pixelsHigh / 4 + 1) * (rep.pixelsWide / 4 + 1)
        print("Subject found. \(result.width)x\(result.height), about \(100 * transparent / total)% transparent. Wrote \(output)")
    }

    /// `CopyVista --selftest-redact [out.png]`: draws fake private text, blacks it out, reads the result again and
    /// checks the secrets are gone while normal text is untouched. Also checks preset merging. Needs no permission.
    static func redact() {
        let w = 1100, h = 560
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let lines = [
            "Account settings",
            "Contact: jane.doe@example.com",
            "API key: sk-live-4f9a8c7b2d1e6f305a9b8c7d",
            "Card: 4111 1111 1111 1111",
            "Owner: Jane Doe",
            "Order total: $1,250.00 for the Acme project",
        ]
        for (i, l) in lines.enumerated() {
            NSAttributedString(string: l, attributes: [.font: NSFont.systemFont(ofSize: 34), .foregroundColor: NSColor.black])
                .draw(at: CGPoint(x: 40, y: CGFloat(h - 80 - i * 80)))
        }
        NSGraphicsContext.restoreGraphicsState()
        let image = ctx.makeImage()!

        let outcome = Redactor.redact(image, kinds: Redactor.defaultKinds, literals: ["Jane Doe"])
        print("Boxes painted: \(outcome.counts)  (total \(outcome.total))")
        print("Still readable after painting: \(outcome.remaining)")
        let after = AINamer.vision(outcome.image).text
        print("Text read after redaction:\n\(after)")
        let leaked = ["jane.doe", "sk-live", "4111", "Jane Doe"].filter { after.localizedCaseInsensitiveContains($0) }
        let kept = after.localizedCaseInsensitiveContains("Order total") && after.localizedCaseInsensitiveContains("Account settings")
        print(leaked.isEmpty ? "PASS: no private text is readable" : "FAIL: still readable: \(leaked)")
        print(kept ? "PASS: normal text is untouched" : "FAIL: normal text was lost")
        let path = CommandLine.arguments.drop { $0 != "--selftest-redact" }.dropFirst().first ?? NSTemporaryDirectory() + "copyvista-redact.png"
        try? Saver.pngData(outcome.image)?.write(to: URL(fileURLWithPath: path))
        print("Wrote \(path)")

        // Presets: a preset fills gaps, explicit values win.
        var request: [String: Any] = ["padding": 10]
        let applied = PresetStore.apply("docs-light", to: &request)
        let ok = applied?.name == "docs-light" && request["padding"] as? Int == 10 && request["background"] as? String == "#f4f1ea" && request["shadow"] as? Bool == true
        print(ok ? "PASS: preset fills gaps and explicit values win" : "FAIL: preset merge gave \(request)")
    }

    /// `CopyVista --selftest-pixelate [dir]`: pixelates fake private text in the real capture view, then runs the
    /// real reading, naming and search on what the app would read. Fails if any of that text comes through.
    /// Needs no permission and doesn't touch your screenshot index.
    @MainActor
    static func pixelate() async -> Bool {
        _ = NSApplication.shared
        let dir = CommandLine.arguments.drop { $0 != "--selftest-pixelate" }.dropFirst().first ?? NSTemporaryDirectory()
        var passed = true
        func check(_ ok: Bool, _ what: String) {
            print("\(ok ? "PASS" : "FAIL"): \(what)")
            if !ok { passed = false }
        }

        // A 900x560 point screen at 2x: long lines of "private" text, each at a different size, then public text.
        let w: CGFloat = 900, h: CGFloat = 560, scale: CGFloat = 2
        let ctx = CGContext(data: nil, width: Int(w * scale), height: Int(h * scale), bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w * scale, height: h * scale))
        ctx.translateBy(x: 0, y: h * scale)
        ctx.scaleBy(x: scale, y: -scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        /// Draws one line and returns the area it covers.
        func write(_ text: String, _ size: CGFloat, y: CGFloat) -> CGRect {
            let s = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.black])
            s.draw(at: CGPoint(x: 40, y: y))
            return CGRect(origin: CGPoint(x: 40, y: y), size: s.size()).insetBy(dx: -4, dy: -2)
        }
        let secrets = [
            write("Zebulon Quarterly Merger Codename", 40, y: 30),
            write("password: hunter-walrus-8821 for the admin account", 20, y: 110),
            write("patient Marigold Thistlewood born in Reykjavik", 13, y: 165),
        ]
        _ = write("Acme invoice 4821 total due", 28, y: 300)
        _ = write("Thank you for your business", 20, y: 360)
        NSGraphicsContext.restoreGraphicsState()
        let screen = ctx.makeImage()!
        let words = ["zebulon", "merger", "codename", "hunter", "walrus", "8821", "marigold", "thistlewood", "reykjavik"]
        func found(in text: String) -> [String] { words.filter { text.localizedCaseInsensitiveContains($0) } }

        func view() -> OverlayView {
            let v = OverlayView(frame: CGRect(x: 0, y: 0, width: w, height: h), snapshot: screen, scale: scale)
            v.debugSelect(v.bounds)
            return v
        }

        // Control: without pixelation every private word is read, so the checks below mean something.
        let control = await AINamer.read(view().renderReadable()!).text
        check(found(in: control).count == words.count, "without pixelation the private words are read (\(found(in: control).count) of \(words.count))")

        /// What an AI tool could get from this drawing: the index text, the names, and search results.
        func examine(_ label: String, _ v: OverlayView) async {
            // Other annotations, drawn across the public text, must not spoil reading it.
            v.debugAddShape(.line, CGRect(x: 40, y: 318, width: 400, height: 0))
            v.debugAddShape(.arrow, CGRect(x: 600, y: 450, width: -250, height: -90))
            let readable = v.renderReadable()!, saved = v.renderImage(annotated: true)!
            try? Saver.pngData(readable)?.write(to: URL(fileURLWithPath: "\(dir)/pixelate-\(label)-readable.png"))
            try? Saver.pngData(saved)?.write(to: URL(fileURLWithPath: "\(dir)/pixelate-\(label)-saved.png"))

            let reading = await AINamer.read(readable)
            check(found(in: reading.text).isEmpty, "\(label): private text is not indexed \(found(in: reading.text))")
            check(reading.text.localizedCaseInsensitiveContains("invoice 4821") && reading.text.localizedCaseInsensitiveContains("your business"),
                  "\(label): public text is still indexed")
            // Both namers: Apple Intelligence where this Mac has it, and the fallback.
            let names = [await AINamer.analyze(reading: reading, appName: "Safari"),
                         AINamer.heuristic(text: reading.text, labels: reading.labels, appName: "Safari")]
            let named = names.map { "\(Saver.sanitize($0.category))/\(Saver.sanitize($0.name))" }
            check(named.allSatisfy { found(in: $0).isEmpty }, "\(label): file and folder names are clean \(named)")
            let entry = IndexEntry(id: "1", path: "/tmp/x.png", name: Saver.sanitize(names[0].name), category: names[0].category, app: "Safari",
                                   date: Date(), width: readable.width, height: readable.height, text: reading.text, labels: reading.labels)
            let hits = words.filter { !ScreenshotIndex.search([entry], query: $0, app: nil, category: nil, days: nil, limit: 5).isEmpty }
            check(hits.isEmpty, "\(label): search finds no private word \(hits)")
            // The saved picture goes to AI tools too, and is read again if the index is ever rebuilt.
            let inPicture = found(in: AINamer.vision(saved).text)
            check(inPicture.isEmpty, "\(label): private text can't be read from the saved picture \(inPicture)")
        }

        for width in [CGFloat(1), 4] {
            let v = view()
            v.adjustWidth(by: Int(width) - Int(v.lineWidth))
            secrets.forEach { v.debugAddPixelate($0) }
            await examine("pixelated, stroke \(Int(width))", v)
        }
        // A magnifier over pixelated text, added before or after it, must not bring the text back.
        for magnifierFirst in [true, false] {
            let v = view()
            let detail = CGRect(x: 120, y: 112, width: 220, height: 24)
            if magnifierFirst { v.debugAddMagnifier(detail) }
            secrets.forEach { v.debugAddPixelate($0) }
            if !magnifierFirst { v.debugAddMagnifier(detail) }
            await examine(magnifierFirst ? "magnifier then pixelate" : "pixelate then magnifier", v)
        }
        print(passed ? "PASS: all pixelation checks" : "FAIL: some pixelation checks")
        return passed
    }

    /// `CopyVista --selftest-shadow out.png`: draws a fake window with a menu, adds the shadow and the docs-light look,
    /// so the result can be checked by eye without Screen Recording access.
    static func shadow() {
        let scale: CGFloat = 2, areaW: CGFloat = 640, areaH: CGFloat = 460
        let w = Int(areaW * scale), h = Int(areaH * scale)
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        // Window at (60, 60) 520x340 points (top-left origin), white with 16pt corners; a small menu over it.
        let window = CGRect(x: 60, y: 60, width: 520, height: 340)
        let winPx = CGRect(x: window.minX * scale, y: CGFloat(h) - window.maxY * scale, width: window.width * scale, height: window.height * scale)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.addPath(CGPath(roundedRect: winPx, cornerWidth: 16 * scale, cornerHeight: 16 * scale, transform: nil))
        ctx.fillPath()
        let menuPx = CGRect(x: 120 * scale, y: CGFloat(h) - 280 * scale, width: 130 * scale, height: 100 * scale)
        ctx.setFillColor(CGColor(gray: 0.96, alpha: 1))
        ctx.addPath(CGPath(roundedRect: menuPx, cornerWidth: 8 * scale, cornerHeight: 8 * scale, transform: nil))
        ctx.fillPath()
        let shadowed = WindowCapture.addShadow(ctx.makeImage()!, behind: window, scale: scale)
        let final = WindowCapture.compose(shadowed, background: WindowCapture.parseBackground("#f4f1ea"), padding: 32 * scale)
        let path = CommandLine.arguments.drop { $0 != "--selftest-shadow" }.dropFirst().first ?? NSTemporaryDirectory() + "copyvista-shadow.png"
        try? Saver.pngData(final)?.write(to: URL(fileURLWithPath: path))
        print("Wrote \(path)  (\(final.width) x \(final.height))")
    }

    static func run() async {
        let w = 900, h = 520
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ns
        let lines = ["Invoice #4821", "Acme Corporation", "Total due: $1,250.00", "Payment due by December 1, 2026", "Thank you for your business"]
        for (i, l) in lines.enumerated() {
            NSAttributedString(string: l, attributes: [.font: NSFont.systemFont(ofSize: i == 0 ? 44 : 28), .foregroundColor: NSColor.black])
                .draw(at: CGPoint(x: 40, y: CGFloat(h - 90 - i * 70)))
        }
        NSGraphicsContext.restoreGraphicsState()
        let image = ctx.makeImage()!

        // Annotation rendering check.
        let rect = Annotation(kind: .rect, color: .systemRed, width: 4, start: CGPoint(x: 30, y: 100))
        rect.end = CGPoint(x: 600, y: 200)
        let arrow = Annotation(kind: .arrow, color: .systemBlue, width: 4, start: CGPoint(x: 700, y: 450))
        arrow.end = CGPoint(x: 420, y: 230)
        let text = Annotation(kind: .text, color: .systemGreen, width: 4, start: CGPoint(x: 620, y: 80))
        text.text = "check this"
        let out = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        out.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        out.translateBy(x: 0, y: CGFloat(h)); out.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: out, flipped: true)
        [rect, arrow, text].forEach { $0.draw(in: []) }
        NSGraphicsContext.restoreGraphicsState()
        let path = CommandLine.arguments.drop { $0 != "--selftest" }.dropFirst().first ?? NSTemporaryDirectory() + "copyvista-selftest.png"
        try? Saver.pngData(out.makeImage()!)?.write(to: URL(fileURLWithPath: path))
        print("Annotated image written to \(path)")

        print("Model status: \(AINamer.modelStatus)")
        let info = await AINamer.analyze(image, appName: "Safari")
        print("AI name:     \(info.name)")
        print("Category:    \(info.category)")
        print("Used Apple Intelligence: \(info.usedAppleIntelligence)")
        print("File would be: \(Saver.sanitize(info.category))/\(Saver.sanitize(info.name)).png")
    }
}

/// `CopyVista --render <dir>`: draws the menu panel and Settings tabs to PNGs (light and dark),
/// without needing any permission.
@MainActor
enum RenderPreview {
    static func run(into dir: String) {
        _ = NSApplication.shared
        let updates = UpdateChecker(appName: "CopyVista", repo: "getguruhat/copyvista-macos")
        let recents = RecentShots.shared
        let sample = FileManager.default.temporaryDirectory.appendingPathComponent("Documents", isDirectory: true)
        try? FileManager.default.createDirectory(at: sample, withIntermediateDirectories: true)
        for (i, name) in ["Acme invoice 4821 total due", "Xcode build error missing module", "Figma onboarding screen draft"].enumerated() {
            let url = sample.appendingPathComponent("\(name).png")
            try? Saver.pngData(sampleImage(hue: CGFloat(i) * 0.2 + 0.55))?.write(to: url)
            recents.add(url)
        }
        for dark in [false, true] {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let suffix = dark ? "-dark" : ""
            snapshot(MenuContent(prefs: .shared, recents: recents, updates: updates,
                                 actions: MenuActions(capture: {}, settings: {}, quit: {})), to: "\(dir)/menu\(suffix).png")
            for tab in SettingsTab.Tab.allCases {
                let t = SettingsTab(); t.current = tab
                snapshot(SettingsView(prefs: .shared, updates: updates, login: LoginItem(), permission: ScreenPermission(), tab: t),
                         to: "\(dir)/settings-\(tab.rawValue.lowercased())\(suffix).png")
            }
        }
        // The capture overlay with its three toolbar cards, on a fake 900x560 screen.
        for dark in [false, true] {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let view = OverlayView(frame: CGRect(x: 0, y: 0, width: 900, height: 560), snapshot: sampleScreen(), scale: 1)
            let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = view
            view.debugSelect(CGRect(x: 120, y: 90, width: 520, height: 300))
            view.setTool(.magnifier)
            view.debugAddMagnifier(CGRect(x: 175, y: 160, width: 130, height: 60))
            view.debugAddPixelate(CGRect(x: 380, y: 280, width: 120, height: 50))
            for open in [false, true] {
                if open { view.debugOpenPalette() }
                view.layoutSubtreeIfNeeded()
                if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/overlay\(open ? "-palette" : "")\(dark ? "-dark" : "").png"))
                }
            }
        }
        // Aspect ratio demo: lock 4:5, pixelate a patch, scale with the wheel logic, export the crop.
        do {
            NSApp.appearance = NSAppearance(named: .aqua)
            let view = OverlayView(frame: CGRect(x: 0, y: 0, width: 900, height: 560), snapshot: sampleScreen(), scale: 2)
            let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = view
            view.debugSelect(CGRect(x: 120, y: 90, width: 520, height: 300))
            view.setAspect(.portrait45)
            view.debugAddPixelate(CGRect(x: 150, y: 150, width: 90, height: 50))
            view.debugOpenAspect()
            view.layoutSubtreeIfNeeded()
            if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/aspect-demo.png"))
            }
            if let img = view.renderImage(annotated: true) {
                print("4:5 crop exported: \(img.width) x \(img.height)  (ratio \(Double(img.width) / Double(img.height)))")
                try? Saver.pngData(img)?.write(to: URL(fileURLWithPath: "\(dir)/aspect-crop.png"))
            }
        }
        print("Rendered to \(dir)")
    }

    private static func sampleScreen() -> CGImage {
        let ctx = CGContext(data: nil, width: 900, height: 560, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.setFillColor(NSColor(white: 0.97, alpha: 1).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: 900, height: 560))
        ctx.setFillColor(NSColor.systemBlue.withAlphaComponent(0.25).cgColor)
        ctx.fill(CGRect(x: 140, y: 200, width: 300, height: 160))
        let gc = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gc
        NSAttributedString(string: "const gravity = 9.81;\nreturn time * acceleration;", attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor.black]).draw(at: CGPoint(x: 150, y: 330))
        NSGraphicsContext.restoreGraphicsState()
        ctx.setFillColor(NSColor.systemOrange.withAlphaComponent(0.3).cgColor)
        ctx.fill(CGRect(x: 460, y: 220, width: 160, height: 120))
        return ctx.makeImage()!
    }

    private static func sampleImage(hue: CGFloat) -> CGImage {
        let ctx = CGContext(data: nil, width: 120, height: 120, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.setFillColor(NSColor(hue: hue.truncatingRemainder(dividingBy: 1), saturation: 0.5, brightness: 0.9, alpha: 1).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 120))
        return ctx.makeImage()!
    }

    private static func snapshot<V: View>(_ view: V, to path: String) {
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
