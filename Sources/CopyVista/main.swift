import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var menu: MenuController!
    private var session: CaptureSession?
    private var capturing = false
    /// A screenshot an AI tool asked for through MCP: the request file's id and why.
    private var pendingRequest: (id: String, reason: String)?
    private let updates = UpdateChecker(appName: "CopyVista", repo: "getguruhat/copyvista-macos")

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        Preferences.shared.applyAppearance()
        createMainMenu()
        menu = MenuController(updates: updates, actions: MenuActions(
            capture: { [weak self] in
                // Let the panel close before the screen is grabbed.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { self?.startCapture() }
            },
            settings: { [weak self] in
                guard let self else { return }
                SettingsWindowController.shared.show(updates: self.updates)
            },
            quit: { NSApp.terminate(nil) }))
        HotKey.register { [weak self] in
            MainActor.assumeIsolated { self?.startCapture() }
        }
        DistributedNotificationCenter.default().addObserver(forName: CaptureRequest.notification, object: nil, queue: .main) { [weak self] note in
            let id = note.userInfo?["id"] as? String
            MainActor.assumeIsolated { self?.handleCaptureRequest(id: id) }
        }
        updates.start()
        // With the menu-bar icon off, opening the app is how you reach the panel. A launch at login stays quiet.
        if !Preferences.shared.showMenuBarIcon, !launchedAtLogin {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.menu.show() }
        }
        if CommandLine.arguments.contains("--show-settings") { openSettings() }
        if CommandLine.arguments.contains("--show-menu") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.menu.show() }
        }
    }

    /// Opening CopyVista again (Applications, Spotlight, Dock) shows the same panel as the menu-bar icon.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        menu.show()
        return true
    }

    /// True when macOS started the app because it is a login item ('oapp' event with 'prdt' = 'lgit').
    private var launchedAtLogin: Bool {
        NSAppleEventManager.shared().currentAppleEvent?
            .paramDescriptor(forKeyword: 0x70726474)?.enumCodeValue == 0x6C676974
    }

    private func createMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "CopyVista")
        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(settings)
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "Quit CopyVista", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appItem.submenu = appMenu
        main.addItem(appItem)
        NSApp.mainMenu = main
    }

    @objc private func openSettings() { SettingsWindowController.shared.show(updates: updates) }

    // MARK: AI tool requests (MCP)

    private func handleCaptureRequest(id: String?) {
        guard let id, let request = CaptureRequest.read(CaptureRequest.requestURL(id)) else { return }
        guard Preferences.shared.mcpEnabled else {
            respond(id, ["status": "error", "message": "Access is off. Turn on \"Let AI tools see my screenshots\" in CopyVista Settings."])
            return
        }
        let kind = request["kind"] as? String ?? "screenshot"
        if kind != "screenshot" {
            Task { @MainActor in await serveWindowRequest(id: id, kind: kind, request: request) }
            return
        }
        guard pendingRequest == nil, session == nil, !capturing else { respond(id, ["status": "busy"]); return }
        let reason = request["reason"] as? String ?? ""
        pendingRequest = (id, reason)
        let ask = reason.isEmpty ? "An AI tool asks for a screenshot" : "An AI tool asks: \(reason)"
        startCapture(hint: "\(ask)  ·  select an area, then Save or Copy  ·  Esc to cancel")
    }

    /// `list_windows` and `capture_window` from an AI tool. Window titles stay hidden for apps the user
    /// hasn't allowed, and a capture asks first unless the user chose "Always allow" for that app.
    private func serveWindowRequest(id: String, kind: String, request original: [String: Any]) async {
        let prefs = Preferences.shared
        // A preset fills in whatever the request left out.
        var request = original
        let preset = PresetStore.apply(original["preset"] as? String, to: &request)
        guard prefs.windowCaptureEnabled else {
            respond(id, ["status": "error", "message": "Window capture is off. Turn on \"Let AI tools capture app windows\" in CopyVista Settings → AI Tools."])
            return
        }
        guard CGPreflightScreenCaptureAccess() else {
            respond(id, ["status": "error", "message": "CopyVista doesn't have Screen Recording permission yet. Ask the user to allow it in System Settings."])
            return
        }
        do {
            let windows = try await WindowCapture.windows()
            if kind == "list_windows" {
                respond(id, ["status": "ok", "windows": WindowCapture.describe(windows, allowed: Set(prefs.alwaysAllowedApps))])
                return
            }
            guard let window = WindowCapture.pick(windows, app: request["app"] as? String, title: request["title"] as? String,
                                                  id: request["window_id"] as? Int),
                  let owner = window.owningApplication else {
                respond(id, ["status": "error", "message": "No matching window. Use list_windows to see what is open, and make sure the app's window isn't minimized."])
                return
            }
            let bundle = owner.bundleIdentifier, appName = owner.applicationName
            if !prefs.alwaysAllowedApps.contains(bundle) {
                switch WindowCapture.askPermission(app: appName, title: window.title) {
                case .deny:
                    respond(id, ["status": "denied", "message": "The user said no. Don't ask again unless they ask you to."])
                    return
                case .always:
                    prefs.alwaysAllowedApps.append(bundle)
                case .once:
                    break
                }
                // The tool may have given up while the question was open.
                guard FileManager.default.fileExists(atPath: CaptureRequest.requestURL(id).path) else { return }
            }
            if request["bring_to_front"] as? Bool == true {
                NSRunningApplication(processIdentifier: owner.processID)?.activate()
                try? await Task.sleep(nanoseconds: 600_000_000)
            }
            guard window.isOnScreen || request["bring_to_front"] as? Bool == true else {
                respond(id, ["status": "error", "message": "That window isn't visible (minimized or on another desktop). Ask the user to show it, or call again with bring_to_front."])
                return
            }
            var options = WindowCapture.Options()
            options.shadow = request["shadow"] as? Bool ?? false
            if let scale = request["scale"] as? Int { options.scale = CGFloat(min(3, max(1, scale))) }
            options.background = WindowCapture.parseBackground(request["background"] as? String)
            options.padding = CGFloat(min(200, max(0, request["padding"] as? Int ?? 0)))
            options.includeTransient = request["include_menus"] as? Bool ?? false
            // Lets a hover tooltip appear, or gives the user a moment to open a menu.
            if let delay = (request["delay"] as? NSNumber)?.doubleValue, delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(min(10, delay) * 1_000_000_000))
            }
            let captured = try await WindowCapture.capture(window, options: options)
            var image = captured.image

            // Sensitive text is painted over before the PNG is written and before its text is indexed.
            let kinds = Redactor.kinds(from: request["redact"])
            let literals = (request["redact_text"] as? [Any])?.compactMap { $0 as? String } ?? []
            var redaction: Redactor.Outcome?
            if !kinds.isEmpty || !literals.isEmpty {
                let source = image
                let outcome = await Task.detached(priority: .userInitiated) { Redactor.redact(source, kinds: kinds, literals: literals) }.value
                image = outcome.image
                redaction = outcome
            }
            guard let png = Saver.pngData(image) else { throw CocoaError(.fileWriteUnknown) }

            let reading = await AINamer.read(ScreenshotIndex.flattenedOnWhite(image))
            // A window title can hold the very thing being redacted, so it stays out of the file name.
            let title = redaction == nil ? (window.title ?? "") : ""
            let requested = (request["name"] as? String) ?? ""
            let name = requested.isEmpty ? (title.isEmpty ? "\(appName) window" : "\(appName) \(title)") : requested
            let url = try Saver.write(png: png, name: name, category: "App windows")
            let parent = url.deletingLastPathComponent()
            let category = parent.standardizedFileURL == prefs.saveFolder.standardizedFileURL ? "" : parent.lastPathComponent
            let entry = ScreenshotIndex.add(url: url, name: url.deletingPathExtension().lastPathComponent, category: category, app: appName,
                                            size: CGSize(width: image.width, height: image.height), reading: reading)
            RecentShots.shared.add(url)
            let hidden = redaction?.total ?? 0
            Toast.shared.show("Captured \(appName)" + (hidden > 0 ? "  ·  \(hidden) hidden" : "") + "  ·  \(url.lastPathComponent)")
            var details: [String: Any] = ["windows_in_picture": captured.included]
            if let preset { details["preset"] = preset.name }
            if request["include_menus"] as? Bool == true, captured.included == 1 {
                details["menus_note"] = "No open menu or popover was found. Open it first (it closes if the app loses focus) and capture again."
            }
            if let redaction {
                details["redacted"] = redaction.counts
                details["redaction_remaining"] = redaction.remaining
            }
            respond(id, ["status": "saved", "entry": entry.id, "window": ["app": appName, "title": window.title ?? ""], "capture": details])
        } catch {
            respond(id, ["status": "error", "message": error.localizedDescription])
        }
    }

    private func respond(_ id: String, _ object: [String: Any]) {
        CaptureRequest.write(object, to: CaptureRequest.responseURL(id))
    }

    private func failPending(_ message: String) {
        guard let request = pendingRequest else { return }
        pendingRequest = nil
        respond(request.id, ["status": "error", "message": message])
    }

    // MARK: Capture

    private func startCapture(hint: String? = nil) {
        guard session == nil, !capturing else { return }

        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
            SettingsWindowController.shared.show(updates: updates)
            failPending("CopyVista doesn't have Screen Recording permission yet. Ask the user to allow it in System Settings.")
            return
        }

        capturing = true
        let front = NSWorkspace.shared.frontmostApplication
        let appName = front?.bundleIdentifier == Bundle.main.bundleIdentifier ? nil : front?.localizedName

        Task { @MainActor in
            defer { capturing = false }
            do {
                let shots = try await ScreenGrabber.grabAll()
                guard !shots.isEmpty else { failPending("No screen could be captured."); return }
                let s = CaptureSession(shots: shots, appName: appName, hint: hint) { [weak self] annotated, readable, action, app in
                    self?.session = nil
                    self?.finish(annotated: annotated, readable: readable, action: action, appName: app)
                }
                session = s
                s.start()
            } catch {
                failPending("Couldn't capture the screen: \(error.localizedDescription)")
                Toast.shared.show("Couldn't capture the screen: \(error.localizedDescription)", symbol: "exclamationmark.triangle.fill")
            }
        }
    }

    private func finish(annotated: CGImage?, readable: CGImage?, action: OverlayAction, appName: String?) {
        let request = pendingRequest
        pendingRequest = nil
        guard action != .cancel, let annotated, let readable else {
            if let request { respond(request.id, ["status": "cancelled"]) }
            return
        }
        let prefs = Preferences.shared
        if action == .copy {
            Saver.copyToClipboard(annotated)
            // An AI tool is waiting for a file, so a copy is saved too.
            guard request != nil else { Toast.shared.show("Copied to clipboard"); return }
        }
        guard let png = Saver.pngData(annotated) else {
            if let request { respond(request.id, ["status": "error", "message": "The image couldn't be encoded."]) }
            return
        }
        if action == .save, prefs.copyOnSave { Saver.copyToClipboard(annotated) }
        Toast.shared.show(prefs.useAI ? "Reading your screenshot…" : "Saving…", symbol: "sparkles", autoHide: nil)
        Task { @MainActor in
            let reading = await AINamer.read(readable)
            var info = ScreenshotInfo(name: Saver.timestampName(), category: "", usedAppleIntelligence: false)
            if prefs.useAI { info = await AINamer.analyze(reading: reading, appName: appName) }
            do {
                let url = try Saver.write(png: png, name: info.name, category: prefs.useAI ? info.category : nil)
                let parent = url.deletingLastPathComponent()
                let category = parent.standardizedFileURL == prefs.saveFolder.standardizedFileURL ? "" : parent.lastPathComponent
                let entry = ScreenshotIndex.add(url: url, name: url.deletingPathExtension().lastPathComponent, category: category,
                                                app: appName, size: CGSize(width: annotated.width, height: annotated.height), reading: reading)
                RecentShots.shared.add(url)
                Toast.shared.show("Saved  ·  \(url.lastPathComponent)")
                if let request { respond(request.id, ["status": "saved", "entry": entry.id]) }
            } catch {
                Toast.shared.show("Couldn't save: \(error.localizedDescription)", symbol: "exclamationmark.triangle.fill")
                if let request { respond(request.id, ["status": "error", "message": error.localizedDescription]) }
            }
        }
    }
}

if CommandLine.arguments.dropFirst().contains("--mcp") {
    // `CopyVista --mcp` is the MCP server for Claude Code, Codex and other clients, not the app.
    MCPServer.run()
} else if let i = CommandLine.arguments.firstIndex(of: "--render"), i + 1 < CommandLine.arguments.count {
    MainActor.assumeIsolated { RenderPreview.run(into: CommandLine.arguments[i + 1]) }
} else if let i = CommandLine.arguments.firstIndex(of: "--selftest-cutout"), i + 2 < CommandLine.arguments.count {
    SelfTest.cutout(input: CommandLine.arguments[i + 1], output: CommandLine.arguments[i + 2])
} else if CommandLine.arguments.contains("--selftest-shadow") {
    SelfTest.shadow()
} else if CommandLine.arguments.contains("--selftest-pixelate") {
    // The capture view must stay on the main thread, which dispatchMain() would give up.
    Task { @MainActor in exit(await SelfTest.pixelate() ? 0 : 1) }
    RunLoop.main.run()
} else if CommandLine.arguments.contains("--selftest-redact") {
    SelfTest.redact()
} else if CommandLine.arguments.contains("--selftest") {
    Task { await SelfTest.run(); exit(0) }
    dispatchMain()
} else {
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
