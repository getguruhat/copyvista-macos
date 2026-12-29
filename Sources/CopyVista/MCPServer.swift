import AppKit

/// `CopyVista --mcp`: a Model Context Protocol server on stdin/stdout, so Claude Code, Codex and
/// other MCP clients can search and look at the user's CopyVista screenshots.
///
/// Reading goes through the screenshot index and needs no running app. Everything is off until the
/// user turns on "Let AI tools see my screenshots" in CopyVista's Settings. A client can only see
/// screenshots CopyVista saved (or that sit in its save folder), by id, and can only ask for a
/// new one: the user still picks the area and presses Save.
enum MCPServer {
    static let supportedVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]
    private static let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"

    static func run() -> Never {
        while let line = readLine(strippingNewline: true) {
            if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            guard let data = line.data(using: .utf8),
                  let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                send(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "parse error"]])
                continue
            }
            handle(message)
        }
        exit(0)
    }

    // MARK: JSON-RPC

    private static func handle(_ message: [String: Any]) {
        guard let method = message["method"] as? String, let id = message["id"] else { return }
        let params = message["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String ?? ""
            reply(id, [
                "protocolVersion": supportedVersions.contains(requested) ? requested : supportedVersions[0],
                "capabilities": ["tools": [:] as [String: Any]],
                "serverInfo": ["name": "copyvista", "title": "CopyVista", "version": appVersion],
                "instructions": """
                    CopyVista is the user's screenshot tool. It names and files every screenshot by what it \
                    shows and keeps the text found in it, so you can find one by content. Use search_screenshots \
                    (an empty query lists the newest) and get_screenshot to see an image. Only open screenshots \
                    that relate to what the user asked, and don't repeat private details from unrelated ones. \
                    If the user needs to show you something on screen, call request_screenshot once: it opens \
                    CopyVista for them to pick an area and waits. Don't call it again if they cancel. \
                    To get a clean screenshot of an app's window (for a website, docs or a bug report), call \
                    list_windows if you need to see what is open, then capture_window. It captures just that \
                    window without the desktop or cursor, saves a PNG in the user's CopyVista folder and returns \
                    its path, so copy that file into the project. The user may be asked to approve; if they \
                    say no, don't ask again. For documentation, pass preset (see list_presets) so every image \
                    matches, and redact whenever the image will be published: it blacks out emails, keys and \
                    card numbers, and the result's capture.redaction_remaining should be 0. To show an open \
                    menu or popover, open it first and pass include_menus. \
                    If a tool says access is off, tell the user to turn on "Let AI tools see my screenshots" in \
                    CopyVista Settings; don't try to work around it.
                    """,
            ])
        case "ping":
            reply(id, [:])
        case "tools/list":
            reply(id, ["tools": tools])
        case "tools/call":
            reply(id, call(params["name"] as? String ?? "", params["arguments"] as? [String: Any] ?? [:]))
        default:
            send(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "method not found: \(method)"]])
        }
    }

    private static func reply(_ id: Any, _ result: [String: Any]) {
        send(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private static func send(_ object: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else { return }
        data.append(0x0A)
        FileHandle.standardOutput.write(data)
    }

    // MARK: Tools

    private static func tool(_ name: String, _ title: String, _ description: String, properties: [String: Any] = [:],
                             required: [String] = [], readOnly: Bool = true) -> [String: Any] {
        [
            "name": name,
            "title": title,
            "description": description,
            "inputSchema": ["type": "object", "properties": properties, "required": required],
            "annotations": ["title": title, "readOnlyHint": readOnly, "destructiveHint": false, "openWorldHint": false],
        ]
    }

    private static let idProperty: [String: Any] = ["id": ["type": "string", "description": "The screenshot's id, from search_screenshots."]]
    private static let imageProperty: [String: Any] = ["include_image": ["type": "boolean", "description": "Attach the image itself. Default true. Set false to get only the text CopyVista read from it."]]

    static let tools: [[String: Any]] = [
        tool("search_screenshots", "Search screenshots",
             "Find the user's screenshots by what they show. Every word of the query must match the file name, folder, app, recognised objects or the text read from the image. An empty query returns the newest. Returns ids, names, dates and a text snippet, not images.",
             properties: [
                "query": ["type": "string", "description": "Words to look for, e.g. \"invoice 4821\" or \"build error\"."],
                "app": ["type": "string", "description": "Only screenshots taken in this app, e.g. Xcode."],
                "category": ["type": "string", "description": "Only this folder/category, e.g. Code, Errors, Documents."],
                "days": ["type": "integer", "description": "Only screenshots from the last N days."],
                "limit": ["type": "integer", "description": "How many, up to 25. Default 10."],
             ]),
        tool("get_screenshot", "Get screenshot",
             "One screenshot: its details, the text CopyVista read from it and, unless turned off, the image (scaled to at most 1568 px).",
             properties: idProperty.merging(imageProperty) { a, _ in a }, required: ["id"]),
        tool("latest_screenshot", "Latest screenshot",
             "The most recent screenshot, with its text and image. Use when the user says \"my last screenshot\" or \"the screenshot I just took\".",
             properties: imageProperty),
        tool("list_windows", "List open windows",
             "The windows open on the user's Mac, by app, with size and whether they are visible. Titles are only shown for apps the user has allowed. Use it to pick an app or window for capture_window. Needs \"Let AI tools capture app windows\" turned on in CopyVista Settings.",
             properties: [:]),
        tool("capture_window", "Capture an app window",
             "Takes a clean screenshot of one app window (no desktop, menu bar, Dock or cursor; rounded corners stay transparent) and saves it as a PNG in the user's CopyVista folder. Returns the file path and the image. The user is asked to approve unless they allowed that app before. The window must be visible (not minimized).",
             properties: [
                "app": ["type": "string", "description": "App name or bundle id, e.g. Safari or com.apple.Safari."],
                "title": ["type": "string", "description": "Part of the window title, to pick one of several windows."],
                "window_id": ["type": "integer", "description": "Exact id from list_windows. Overrides app and title."],
                "shadow": ["type": "boolean", "description": "Include the window's drop shadow. Default false."],
                "scale": ["type": "integer", "description": "Pixels per point, 1 to 3. Default: the display's own (2 on Retina)."],
                "background": ["type": "string", "description": "transparent (default), white, black, or a hex colour like #1a1b26."],
                "padding": ["type": "integer", "description": "Margin around the window in points, 0 to 200, filled with the background. Default 0."],
                "name": ["type": "string", "description": "File name without extension. Defaults to the app and window title."],
                "bring_to_front": ["type": "boolean", "description": "Activate the app first. Default false. Don't use it with include_menus: switching apps closes open menus."],
                "preset": ["type": "string", "description": "A saved look from list_presets (e.g. docs-light), so every image in a set matches. Anything else you pass here overrides the preset."],
                "redact": ["description": "Black out sensitive text before the image is saved. true = emails, secrets (API keys, tokens, private keys) and card numbers. Or a list of kinds: email, secrets, cards, phone, or \"all\". The result says how many were hidden and whether any are still readable (redaction_remaining should be 0). Use it for anything that will be published.", "oneOf": [["type": "boolean"], ["type": "array", "items": ["type": "string"]]]],
                "redact_text": ["type": "array", "items": ["type": "string"], "description": "Extra exact strings to black out wherever they appear, e.g. a person's name or an internal host name (3+ characters each)."],
                "include_menus": ["type": "boolean", "description": "Also capture the app's open menus, popovers and tooltips that overlap the window, in place. Open the menu first (for example by clicking it); it closes if the app loses focus. Approve the app with \"Always allow\" beforehand, because the permission question itself would close the menu."],
                "delay": ["type": "number", "description": "Seconds to wait before capturing, 0 to 10. Use it after hovering something so a tooltip has time to appear."],
                "include_image": imageProperty["include_image"]!,
             ], readOnly: false),
        tool("list_presets", "List style presets",
             "The saved looks for window captures (background, padding, shadow, scale, redaction). Built-in: docs-light and docs-dark. Pass a name to capture_window as `preset`.",
             properties: [:]),
        tool("save_preset", "Save a style preset",
             "Saves or replaces a named look for window captures so every screenshot in a set of docs matches. Only the fields you give are stored. Saving under a built-in name replaces it until deleted.",
             properties: [
                "name": ["type": "string", "description": "Letters, digits, - or _, up to 32 characters, e.g. docs-site."],
                "background": ["type": "string", "description": "transparent, white, black, gray or a hex colour like #f4f1ea."],
                "padding": ["type": "integer", "description": "Margin around the window in points, 0 to 200."],
                "shadow": ["type": "boolean", "description": "Include the window's drop shadow."],
                "scale": ["type": "integer", "description": "Pixels per point, 1 to 3."],
                "redact": ["description": "true, or a list of kinds (email, secrets, cards, phone, all), to black out sensitive text on every capture made with this preset. An empty list turns redaction off.", "oneOf": [["type": "boolean"], ["type": "array", "items": ["type": "string"]]]],
             ], required: ["name"], readOnly: false),
        tool("delete_preset", "Delete a style preset",
             "Deletes a saved preset. A built-in preset that had been replaced comes back. Built-ins can't be removed.",
             properties: ["name": ["type": "string", "description": "The preset's name."]], required: ["name"], readOnly: false),
        tool("request_screenshot", "Ask the user for a screenshot",
             "Opens CopyVista on the user's screen so they can select an area and press Save or Copy, then returns that screenshot. They stay in control and can cancel. Use when you need to see something on their screen. Waits up to 90 seconds.",
             properties: [
                "reason": ["type": "string", "description": "Shown to the user, e.g. \"the error in your terminal\". Keep it short."],
                "timeout": ["type": "integer", "description": "Seconds to wait, 10 to 300. Default 90."],
             ] .merging(imageProperty) { a, _ in a }, readOnly: false),
    ]

    private static let accessOff = "Access is off. Ask the user to turn on \"Let AI tools see my screenshots\" in CopyVista Settings (menu bar icon → gear)."

    private static func call(_ name: String, _ args: [String: Any]) -> [String: Any] {
        guard Preferences.mcpAllowed else { return failure(accessOff) }
        let folder = Preferences.currentSaveFolder()
        let includeImage = args["include_image"] as? Bool ?? true
        switch name {
        case "search_screenshots":
            let entries = ScreenshotIndex.sync(saveFolder: folder)
            let limit = min(25, max(1, args["limit"] as? Int ?? 10))
            let hits = ScreenshotIndex.search(entries, query: args["query"] as? String ?? "", app: args["app"] as? String,
                                              category: args["category"] as? String, days: args["days"] as? Int, limit: limit)
            return json(["count": hits.count, "screenshots": hits.map { summary($0.entry, snippet: $0.snippet) }])
        case "get_screenshot":
            let id = args["id"] as? String ?? ""
            guard let entry = ScreenshotIndex.sync(saveFolder: folder).first(where: { $0.id == id }) else {
                return failure("No screenshot with id \"\(id)\". Use search_screenshots to find ids.")
            }
            return describe(entry, includeImage: includeImage)
        case "latest_screenshot":
            guard let entry = ScreenshotIndex.sync(saveFolder: folder).max(by: { $0.date < $1.date }) else {
                return failure("There are no screenshots yet.")
            }
            return describe(entry, includeImage: includeImage)
        case "list_presets":
            return json(["presets": PresetStore.all().sorted { $0.key < $1.key }.map { name, p in
                var d: [String: Any] = ["name": name, "summary": p.summary, "builtIn": PresetStore.builtIn[name] != nil && PresetStore.custom()[name] == nil]
                if let v = p.background { d["background"] = v }
                if let v = p.padding { d["padding"] = v }
                if let v = p.shadow { d["shadow"] = v }
                if let v = p.scale { d["scale"] = v }
                if let v = p.redact { d["redact"] = v }
                return d
            }])
        case "save_preset":
            return savePreset(args)
        case "delete_preset":
            let name = args["name"] as? String ?? ""
            do {
                if try PresetStore.delete(name: name) { return json(["deleted": PresetStore.key(name)]) }
                return failure(PresetStore.builtIn[PresetStore.key(name)] != nil
                               ? "\"\(PresetStore.key(name))\" is built in and can't be deleted."
                               : "No saved preset called \"\(name)\". Use list_presets.")
            } catch { return failure(error.localizedDescription) }
        case "list_windows", "capture_window":
            guard Preferences.windowCaptureAllowed else {
                return failure("Window capture is off. Ask the user to turn on \"Let AI tools capture app windows\" in CopyVista Settings → AI Tools.")
            }
            if name == "list_windows" { return listWindows() }
            return captureWindow(args, includeImage: includeImage)
        case "request_screenshot":
            return requestScreenshot(reason: args["reason"] as? String, timeout: args["timeout"] as? Int, includeImage: includeImage)
        default:
            return failure("unknown tool \(name)")
        }
    }

    private static func summary(_ e: IndexEntry, snippet: String? = nil) -> [String: Any] {
        var d: [String: Any] = [
            "id": e.id, "name": e.name, "date": ISO8601DateFormatter().string(from: e.date),
            "size": "\(e.width)x\(e.height)", "path": e.path,
        ]
        if !e.category.isEmpty { d["category"] = e.category }
        if let app = e.app { d["app"] = app }
        if !e.labels.isEmpty { d["objects"] = e.labels }
        if let snippet { d["match"] = snippet }
        return d
    }

    private static func describe(_ e: IndexEntry, includeImage: Bool, extra: [String: Any] = [:]) -> [String: Any] {
        var info = summary(e)
        info.merge(extra) { a, _ in a }
        info["text"] = e.text.isEmpty ? "(no text found)" : e.text
        var content: [[String: Any]] = [["type": "text", "text": pretty(info)]]
        if includeImage {
            if let image = ScreenshotIndex.encodedImage(URL(fileURLWithPath: e.path)) {
                content.append(["type": "image", "data": image.base64, "mimeType": image.mime])
            } else {
                content.append(["type": "text", "text": "The image file couldn't be read."])
            }
        }
        return ["content": content, "isError": false]
    }

    // MARK: Asking the user

    /// Hands a request to the running CopyVista app and waits for its answer. Returns the answer file's
    /// contents, or a ready-made failure result.
    private static func roundTrip(_ payload: [String: Any], timeout: Int) -> (answer: [String: Any]?, failure: [String: Any]?) {
        guard ensureAppRunning() else {
            return (nil, failure("CopyVista isn't running and couldn't be opened. Ask the user to open CopyVista from Applications."))
        }
        let id = String(UUID().uuidString.lowercased().prefix(12))
        var body = payload
        body["created"] = Date().timeIntervalSince1970
        CaptureRequest.write(body, to: CaptureRequest.requestURL(id))
        DistributedNotificationCenter.default().postNotificationName(CaptureRequest.notification, object: nil,
                                                                     userInfo: ["id": id], deliverImmediately: true)
        defer {
            try? FileManager.default.removeItem(at: CaptureRequest.requestURL(id))
            try? FileManager.default.removeItem(at: CaptureRequest.responseURL(id))
        }
        let deadline = Date().addingTimeInterval(Double(timeout))
        while Date() < deadline {
            if let answer = CaptureRequest.read(CaptureRequest.responseURL(id)) { return (answer, nil) }
            Thread.sleep(forTimeInterval: 0.4)
        }
        return (nil, failure("CopyVista didn't answer in time. The user may not have responded."))
    }

    /// Turns the app's answer into a tool result; `saved` is handled by the caller.
    private static func problem(_ answer: [String: Any]) -> [String: Any] {
        switch answer["status"] as? String {
        case "cancelled": return failure("The user cancelled. Don't ask again unless they ask you to.")
        case "denied": return failure(answer["message"] as? String ?? "The user said no. Don't ask again unless they ask you to.")
        case "busy": return failure("CopyVista is already capturing. Try again in a moment.")
        default: return failure(answer["message"] as? String ?? "CopyVista couldn't take the screenshot.")
        }
    }

    private static func requestScreenshot(reason: String?, timeout: Int?, includeImage: Bool) -> [String: Any] {
        let shown = String((reason ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        let result = roundTrip(["kind": "screenshot", "reason": shown], timeout: min(300, max(10, timeout ?? 90)))
        if let failure = result.failure { return failure }
        guard let answer = result.answer else { return failure("No answer.") }
        if answer["status"] as? String == "saved" {
            if let entry = ScreenshotIndex.load().first(where: { $0.id == (answer["entry"] as? String ?? "") }) {
                return describe(entry, includeImage: includeImage)
            }
            return failure("The screenshot was saved but couldn't be found in the index.")
        }
        return problem(answer)
    }

    private static func listWindows() -> [String: Any] {
        let result = roundTrip(["kind": "list_windows"], timeout: 20)
        if let failure = result.failure { return failure }
        guard let answer = result.answer, answer["status"] as? String == "ok" else { return problem(result.answer ?? [:]) }
        return json(["windows": answer["windows"] ?? []])
    }

    private static func captureWindow(_ args: [String: Any], includeImage: Bool) -> [String: Any] {
        var payload: [String: Any] = ["kind": "window"]
        for key in ["app", "title", "window_id", "shadow", "scale", "background", "padding", "name", "bring_to_front",
                    "preset", "redact", "redact_text", "include_menus", "delay"] {
            if let value = args[key] { payload[key] = value }
        }
        guard payload["app"] != nil || payload["window_id"] != nil else { return failure("Give an app name or a window_id from list_windows.") }
        if let preset = args["preset"] as? String, PresetStore.find(preset) == nil {
            return failure("No preset called \"\(preset)\". Available: \(PresetStore.names.joined(separator: ", ")).")
        }
        let result = roundTrip(payload, timeout: 90)
        if let failure = result.failure { return failure }
        guard let answer = result.answer else { return failure("No answer.") }
        if answer["status"] as? String == "saved" {
            if let entry = ScreenshotIndex.load().first(where: { $0.id == (answer["entry"] as? String ?? "") }) {
                return describe(entry, includeImage: includeImage,
                                extra: ["window": answer["window"] ?? [:], "capture": answer["capture"] ?? [:]])
            }
            return failure("The screenshot was saved but couldn't be found in the index.")
        }
        return problem(answer)
    }

    private static func savePreset(_ args: [String: Any]) -> [String: Any] {
        var preset = StylePreset()
        if let v = args["background"] as? String {
            guard WindowCapture.isValidBackground(v) else { return failure("background must be transparent, white, black, gray or a hex colour like #f4f1ea.") }
            preset.background = v
        }
        if let v = args["padding"] as? Int { preset.padding = min(200, max(0, v)) }
        if let v = args["shadow"] as? Bool { preset.shadow = v }
        if let v = args["scale"] as? Int { preset.scale = min(3, max(1, v)) }
        if let v = args["redact"] {
            let kinds = Redactor.kinds(from: v).map(\.rawValue).sorted()
            preset.redact = kinds
        }
        guard preset != StylePreset() else { return failure("Give at least one of background, padding, shadow, scale or redact.") }
        do {
            let saved = try PresetStore.save(name: args["name"] as? String ?? "", preset: preset)
            return json(["saved": saved, "summary": preset.summary])
        } catch {
            return failure(error.localizedDescription)
        }
    }

    /// Opens CopyVista in the background if it isn't running, and waits for it to start listening.
    private static func ensureAppRunning() -> Bool {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.guruhat.CopyVista"
        func running() -> Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty }
        if running() { return true }
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        let bundle = Bundle.main.bundleURL
        open.arguments = bundle.pathExtension == "app" ? ["-g", bundle.path] : ["-g", "-b", bundleID]
        open.standardOutput = FileHandle.nullDevice
        open.standardError = FileHandle.nullDevice
        try? open.run()
        open.waitUntilExit()
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if running() { Thread.sleep(forTimeInterval: 1.5); return true }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return false
    }

    // MARK: Results

    private static func pretty(_ object: Any) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    private static func json(_ object: [String: Any]) -> [String: Any] {
        ["content": [["type": "text", "text": pretty(object)]], "isError": false]
    }

    private static func failure(_ message: String) -> [String: Any] {
        ["content": [["type": "text", "text": message]], "isError": true]
    }
}
