import AppKit
import ScreenCaptureKit

/// Clean screenshots of one app's window (no desktop, menu bar, Dock or cursor), for AI tools that
/// ask through MCP. It runs inside the CopyVista app, which holds the Screen Recording permission.
enum WindowCapture {
    struct Options {
        var shadow = false
        /// Pixels per point. nil = the display's own (2 on Retina).
        var scale: CGFloat?
        /// nil = keep transparent corners and background.
        var background: NSColor?
        var padding: CGFloat = 0
        /// Also capture the app's open menus, popovers and tooltips that overlap the window.
        var includeTransient = false
    }

    struct Captured {
        var image: CGImage
        /// Windows in the picture: the window itself plus any menus or popovers that came with it.
        var included: Int
    }

    /// Normal app windows: not menu-bar items, tiny panels or CopyVista's own.
    static func windows() async throws -> [SCWindow] {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        return content.windows.filter {
            $0.windowLayer == 0 && $0.frame.width >= 80 && $0.frame.height >= 60
                && $0.owningApplication != nil
                && $0.owningApplication?.bundleIdentifier != Bundle.main.bundleIdentifier
        }
    }

    /// The window the request means: an exact id, else the app (name or bundle id contains `app`),
    /// preferring one whose title contains `title`, then a visible one, then the biggest.
    static func pick(_ windows: [SCWindow], app: String?, title: String?, id: Int?) -> SCWindow? {
        if let id { return windows.first { Int($0.windowID) == id } }
        guard let app = app?.trimmingCharacters(in: .whitespaces), !app.isEmpty else { return nil }
        let ofApp = windows.filter {
            $0.owningApplication?.applicationName.localizedCaseInsensitiveContains(app) == true
                || $0.owningApplication?.bundleIdentifier.localizedCaseInsensitiveContains(app) == true
        }
        let titled = title.flatMap { t in t.isEmpty ? nil : ofApp.filter { $0.title?.localizedCaseInsensitiveContains(t) == true } } ?? ofApp
        let pool = titled.isEmpty ? ofApp : titled
        return pool.max { a, b in
            if a.isOnScreen != b.isOnScreen { return !a.isOnScreen }
            if a.isActive != b.isActive { return !a.isActive }
            return a.frame.width * a.frame.height < b.frame.width * b.frame.height
        }
    }

    /// Titles can be private (tab names, document names), so they're only shown for allowed apps.
    static func describe(_ windows: [SCWindow], allowed: Set<String>) -> [[String: Any]] {
        windows.map { w in
            let bundle = w.owningApplication?.bundleIdentifier ?? ""
            var d: [String: Any] = [
                "id": Int(w.windowID), "app": w.owningApplication?.applicationName ?? "", "bundleId": bundle,
                "size": "\(Int(w.frame.width))x\(Int(w.frame.height))", "visible": w.isOnScreen, "frontmost": w.isActive,
            ]
            if allowed.contains(bundle) { d["title"] = w.title ?? "" } else { d["titleHidden"] = true }
            return d
        }
    }

    static func capture(_ window: SCWindow, options: Options) async throws -> Captured {
        if options.includeTransient, let withMenus = try await captureWithTransients(window, options: options) { return withMenus }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let info = SCShareableContent.info(for: filter)
        let scale = options.scale ?? CGFloat(info.pointPixelScale)
        let config = SCStreamConfiguration()
        config.width = max(1, Int(info.contentRect.width * scale))
        config.height = max(1, Int(info.contentRect.height * scale))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = !options.shadow
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return Captured(image: compose(image, background: options.background, padding: options.padding * scale), included: 1)
    }

    /// Points of room around the window for its drop shadow when a menu is captured with it.
    private static let shadowMargin: CGFloat = 56

    /// The window together with the same app's open menus, popovers and tooltips (the things that sit above it
    /// and vanish when focus moves). They are drawn in place, so a menu that hangs past the window's edge is
    /// kept, and the picture is cropped to everything together. Nil when no such window is open.
    private static func captureWithTransients(_ window: SCWindow, options: Options) async throws -> Captured? {
        guard let pid = window.owningApplication?.processID else { return nil }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let windowArea = window.frame.width * window.frame.height
        let extras = content.windows.filter { w in
            guard w.windowID != window.windowID, w.isOnScreen, w.owningApplication?.processID == pid else { return false }
            // Layers 24 and 25 are the menu bar strip and the app's menu-bar icons, not menus.
            guard w.windowLayer != 24, w.windowLayer != 25 else { return false }
            guard w.frame.width >= 4, w.frame.height >= 4, w.frame.intersects(window.frame) else { return false }
            // Another normal window of the app only counts if it's small, like a popover attached to this one.
            if w.windowLayer == 0 { return w.frame.width * w.frame.height < windowArea * 0.6 }
            return true
        }
        guard !extras.isEmpty else { return nil }
        let center = CGPoint(x: window.frame.midX, y: window.frame.midY)
        guard let display = content.displays.first(where: { $0.frame.contains(center) }) ?? content.displays.first else { return nil }
        var area = window.frame
        for w in extras { area = area.union(w.frame) }
        // The window's drop shadow is drawn outside its frame, so without extra room it would be cropped off.
        if options.shadow { area = area.insetBy(dx: -shadowMargin, dy: -shadowMargin) }
        area = area.intersection(display.frame)
        guard !area.isNull, area.width > 0, area.height > 0 else { return nil }

        let filter = SCContentFilter(display: display, including: [window] + extras)
        let scale = options.scale ?? CGFloat(SCShareableContent.info(for: filter).pointPixelScale)
        let config = SCStreamConfiguration()
        config.sourceRect = CGRect(x: area.minX - display.frame.minX, y: area.minY - display.frame.minY, width: area.width, height: area.height)
        config.width = max(1, Int(area.width * scale))
        config.height = max(1, Int(area.height * scale))
        config.showsCursor = false
        config.backgroundColor = .clear
        var image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        // Capturing several windows through the display leaves out the window's own shadow, so one is drawn behind it.
        if options.shadow {
            let windowRect = CGRect(x: window.frame.minX - area.minX, y: window.frame.minY - area.minY,
                                    width: window.frame.width, height: window.frame.height)
            image = addShadow(image, behind: windowRect, scale: CGFloat(image.width) / area.width)
        }
        return Captured(image: compose(image, background: options.background, padding: options.padding * scale), included: 1 + extras.count)
    }

    /// Draws a soft drop shadow behind a window inside `image`. `windowRect` is in points, origin top left.
    static func addShadow(_ image: CGImage, behind windowRect: CGRect, scale: CGFloat) -> CGImage {
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return image }
        let rect = CGRect(x: windowRect.minX * scale, y: CGFloat(image.height) - windowRect.maxY * scale,
                          width: windowRect.width * scale, height: windowRect.height * scale)
        // The corner radius is a little bigger than a real window's, so the fill never peeks out at the corners.
        let shape = CGPath(roundedRect: rect, cornerWidth: 24 * scale, cornerHeight: 24 * scale, transform: nil)
        ctx.setShadow(offset: CGSize(width: 0, height: -12 * scale), blur: 36 * scale, color: CGColor(gray: 0, alpha: 0.27))
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.addPath(shape)
        ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx.makeImage() ?? image
    }

    /// True for "transparent", "none", "white", "black", "gray" or a 6-digit hex colour.
    static func isValidBackground(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased()
        if ["transparent", "none", "white", "black", "gray", "grey"].contains(t) { return true }
        let hex = t.hasPrefix("#") ? String(t.dropFirst()) : t
        return hex.count == 6 && UInt32(hex, radix: 16) != nil
    }

    /// Puts the image on a solid colour and/or adds a margin. With neither it returns the image as is.
    static func compose(_ image: CGImage, background: NSColor?, padding: CGFloat) -> CGImage {
        let pad = Int(padding.rounded())
        guard background != nil || pad > 0,
              let ctx = CGContext(data: nil, width: image.width + pad * 2, height: image.height + pad * 2, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return image }
        if let background {
            ctx.setFillColor(background.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        }
        ctx.draw(image, in: CGRect(x: pad, y: pad, width: image.width, height: image.height))
        return ctx.makeImage() ?? image
    }

    /// "transparent" (default), "white", "black", or a hex colour like "#1a1b26".
    static func parseBackground(_ text: String?) -> NSColor? {
        guard let t = text?.trimmingCharacters(in: .whitespaces).lowercased(), !t.isEmpty, t != "transparent", t != "none" else { return nil }
        switch t {
        case "white": return .white
        case "black": return .black
        case "gray", "grey": return NSColor(white: 0.5, alpha: 1)
        default:
            let hex = t.hasPrefix("#") ? String(t.dropFirst()) : t
            guard hex.count == 6, let v = UInt32(hex, radix: 16) else { return nil }
            return NSColor(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255,
                           blue: CGFloat(v & 255) / 255, alpha: 1)
        }
    }

    enum Decision { case once, always, deny }

    /// Asks the user before an AI tool captures a window, unless they chose "Always allow" for the app.
    @MainActor
    static func askPermission(app: String, title: String?) -> Decision {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Let an AI tool capture \(app)?"
        let what = (title?.isEmpty == false) ? "the “\(title!)” window in \(app)" : "a window in \(app)"
        alert.informativeText = "An AI tool is asking CopyVista for a clean screenshot of \(what). The image is saved in your CopyVista folder and sent to that tool."
        alert.addButton(withTitle: "Allow once")
        alert.addButton(withTitle: "Always allow \(app)")
        alert.addButton(withTitle: "Deny")
        alert.window.level = .floating
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .once
        case .alertSecondButtonReturn: return .always
        default: return .deny
        }
    }
}
