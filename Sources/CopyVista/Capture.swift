import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit

enum HotKey {
    static var handler: (() -> Void)?
    private static var ref: EventHotKeyRef?

    /// Registers the global shortcut ⌘⇧2.
    static func register(_ callback: @escaping () -> Void) {
        handler = callback
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { HotKey.handler?() }
            return noErr
        }, 1, &spec, nil, nil)
        RegisterEventHotKey(UInt32(kVK_ANSI_2), UInt32(cmdKey | shiftKey),
                            EventHotKeyID(signature: 0x43565748, id: 1),
                            GetApplicationEventTarget(), 0, &ref)
    }
}

enum ScreenGrabber {
    /// Captures every display at native resolution.
    @MainActor
    static func grabAll() async throws -> [(screen: NSScreen, image: CGImage)] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        var result: [(NSScreen, CGImage)] = []
        for screen in NSScreen.screens {
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                  let display = content.displays.first(where: { $0.displayID == id }) else { continue }
            let cfg = SCStreamConfiguration()
            cfg.width = Int(screen.frame.width * screen.backingScaleFactor)
            cfg.height = Int(screen.frame.height * screen.backingScaleFactor)
            cfg.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(display: display, excludingWindows: []), configuration: cfg)
            result.append((screen, image))
        }
        return result
    }
}

/// One capture interaction: an overlay window per display, closed together.
@MainActor
final class CaptureSession: OverlayDelegate {
    private var windows: [OverlayWindow] = []
    private let appName: String?
    private let onFinish: (CGImage?, CGImage?, OverlayAction, String?) -> Void

    /// onFinish(annotatedImage, readableImage, action, frontmostAppName). The readable image is for naming and search.
    init(shots: [(screen: NSScreen, image: CGImage)], appName: String?, hint: String? = nil,
         onFinish: @escaping (CGImage?, CGImage?, OverlayAction, String?) -> Void) {
        self.appName = appName
        self.onFinish = onFinish
        for shot in shots {
            let w = OverlayWindow(contentRect: shot.screen.frame, styleMask: .borderless, backing: .buffered, defer: false, screen: shot.screen)
            w.level = .screenSaver
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.isReleasedWhenClosed = false
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            let v = OverlayView(frame: CGRect(origin: .zero, size: shot.screen.frame.size),
                                snapshot: shot.image, scale: shot.screen.backingScaleFactor)
            v.delegate = self
            if let hint { v.idleHint = hint }
            w.contentView = v
            windows.append(w)
        }
    }

    func start() {
        NSApp.activate(ignoringOtherApps: true)
        for w in windows {
            w.makeKeyAndOrderFront(nil)
            w.makeFirstResponder(w.contentView)
        }
        NSCursor.crosshair.push()
    }

    func overlayDidBeginSelecting(_ view: OverlayView) {
        // Selection started on one display: dismiss the overlays on the others.
        for w in windows where w.contentView !== view {
            w.orderOut(nil)
        }
        windows.removeAll { !$0.isVisible }
    }

    func overlay(_ view: OverlayView, perform action: OverlayAction) {
        var annotated: CGImage?, readable: CGImage?
        if action != .cancel {
            annotated = view.renderImage(annotated: true)
            readable = view.renderReadable()
        }
        NSCursor.pop()
        windows.forEach { $0.orderOut(nil); $0.contentView = nil }
        windows.removeAll()
        onFinish(annotated, readable, action, appName)
    }
}
