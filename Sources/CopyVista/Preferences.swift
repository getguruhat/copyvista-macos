import AppKit
import ServiceManagement
import SwiftUI

enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

/// Everything the user can change, saved to UserDefaults.
final class Preferences: ObservableObject {
    static let shared = Preferences()
    private let d = UserDefaults.standard

    @Published var saveFolder: URL { didSet { d.set(saveFolder.path, forKey: "saveFolder") } }
    @Published var sortByCategory: Bool { didSet { d.set(sortByCategory, forKey: "sortByCategory") } }
    @Published var useAI: Bool { didSet { d.set(useAI, forKey: "useAI") } }
    @Published var copyOnSave: Bool { didSet { d.set(copyOnSave, forKey: "copyOnSave") } }
    /// Whether CopyVista shows its icon in the menu bar. When off, opening the app shows the same panel instead.
    @Published var showMenuBarIcon: Bool { didSet { d.set(showMenuBarIcon, forKey: "showMenuBarIcon") } }
    /// Whether AI tools (Claude Code, Codex, …) may see screenshots through `CopyVista --mcp`. On by default.
    @Published var mcpEnabled: Bool { didSet { d.set(mcpEnabled, forKey: "mcpEnabled") } }
    /// Whether AI tools may ask CopyVista for a clean screenshot of an app's window. On by default; each app still asks first.
    @Published var windowCaptureEnabled: Bool { didSet { d.set(windowCaptureEnabled, forKey: "windowCaptureEnabled") } }
    /// Bundle ids of apps the user chose "Always allow" for, so their windows are captured without asking.
    @Published var alwaysAllowedApps: [String] { didSet { d.set(alwaysAllowedApps, forKey: "alwaysAllowedApps") } }
    /// Toolbar items the user unticked in Settings → Toolbar (raw values of ToolbarItem).
    @Published var hiddenToolbarItems: [String] { didSet { d.set(hiddenToolbarItems, forKey: "hiddenToolbarItems") } }
    /// Last selection shape picked on the capture toolbar (raw value of AspectRatio).
    var aspectRatio: AspectRatio {
        get { AspectRatio(rawValue: d.integer(forKey: "aspectRatio")) ?? .custom }
        set { d.set(newValue.rawValue, forKey: "aspectRatio") }
    }
    @Published var appearance: AppAppearance {
        didSet { d.set(appearance.rawValue, forKey: "appearance"); applyAppearance() }
    }

    private init() {
        d.register(defaults: ["sortByCategory": true, "useAI": true, "copyOnSave": false, "mcpEnabled": true, "showMenuBarIcon": true, "windowCaptureEnabled": true])
        saveFolder = Preferences.currentSaveFolder()
        mcpEnabled = d.bool(forKey: "mcpEnabled")
        sortByCategory = d.bool(forKey: "sortByCategory")
        useAI = d.bool(forKey: "useAI")
        copyOnSave = d.bool(forKey: "copyOnSave")
        showMenuBarIcon = d.bool(forKey: "showMenuBarIcon")
        windowCaptureEnabled = d.bool(forKey: "windowCaptureEnabled")
        alwaysAllowedApps = d.stringArray(forKey: "alwaysAllowedApps") ?? []
        hiddenToolbarItems = d.stringArray(forKey: "hiddenToolbarItems") ?? []
        appearance = AppAppearance(rawValue: d.string(forKey: "appearance") ?? "") ?? .system
    }

    /// The save folder as stored, readable without the app running (the MCP process uses it).
    static func currentSaveFolder() -> URL {
        if let p = UserDefaults.standard.string(forKey: "saveFolder") { return URL(fileURLWithPath: p, isDirectory: true) }
        return FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CopyVista", isDirectory: true)
    }

    /// Both AI switches are on unless the user turned them off. The MCP process never creates `Preferences.shared`,
    /// so it can't rely on registered defaults: a key that was never set counts as on.
    static var windowCaptureAllowed: Bool { UserDefaults.standard.object(forKey: "windowCaptureEnabled") as? Bool ?? true }

    static var mcpAllowed: Bool { UserDefaults.standard.object(forKey: "mcpEnabled") as? Bool ?? true }

    func isShown(_ item: ToolbarItem) -> Bool { item.isRequired || !hiddenToolbarItems.contains(item.rawValue) }

    func setShown(_ item: ToolbarItem, _ shown: Bool) {
        hiddenToolbarItems.removeAll { $0 == item.rawValue }
        if !shown, !item.isRequired { hiddenToolbarItems.append(item.rawValue) }
    }

    func applyAppearance() { NSApp?.appearance = appearance.nsAppearance }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.directoryURL = saveFolder
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url { saveFolder = url }
    }

    var folderDisplay: String { (saveFolder.path as NSString).abbreviatingWithTildeInPath }
}

/// The last few screenshots saved, newest first, for the menu panel.
final class RecentShots: ObservableObject {
    static let shared = RecentShots()
    struct Item: Codable, Identifiable, Equatable {
        var path: String
        var date: Date
        var id: String { path }
        var url: URL { URL(fileURLWithPath: path) }
    }

    @Published private(set) var items: [Item] = []
    private let key = "recentShots"

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([Item].self, from: data) { items = saved }
        prune()
    }

    func add(_ url: URL) {
        items.removeAll { $0.path == url.path }
        items.insert(Item(path: url.path, date: Date()), at: 0)
        items = Array(items.prefix(5))
        persist()
    }

    /// Drops files that were moved or deleted.
    func prune() {
        let kept = items.filter { FileManager.default.fileExists(atPath: $0.path) }
        if kept != items { items = kept; persist() }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(items) { UserDefaults.standard.set(data, forKey: key) }
    }
}

/// Whether CopyVista opens at login. Read from the system each time, since it can also be
/// changed in System Settings → General → Login Items.
final class LoginItem: ObservableObject {
    @Published var enabled = SMAppService.mainApp.status == .enabled
    @Published var problem: String?

    func refresh() { enabled = SMAppService.mainApp.status == .enabled }

    func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            problem = SMAppService.mainApp.status == .requiresApproval
                ? "Allow CopyVista in System Settings → General → Login Items." : nil
        } catch {
            problem = error.localizedDescription
        }
        enabled = SMAppService.mainApp.status == .enabled
    }
}

/// Screen Recording permission, re-read whenever the app becomes active.
final class ScreenPermission: ObservableObject {
    @Published var granted = CGPreflightScreenCaptureAccess()

    init() {
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        }
    }

    func refresh() { granted = CGPreflightScreenCaptureAccess() }

    func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}
