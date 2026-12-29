import AppKit
import SwiftUI

final class SettingsWindowController {
    static let shared = SettingsWindowController()
    private(set) var window: NSWindow?
    let tab = SettingsTab()

    func show(updates: UpdateChecker) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        // A hosting controller, so the window follows the content's height when the tab changes.
        let hosting = NSHostingController(rootView: SettingsView(prefs: .shared, updates: updates, login: LoginItem(),
                                                                 permission: ScreenPermission(), tab: tab))
        hosting.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable]
        window.title = "CopyVista Settings"
        window.isReleasedWhenClosed = false
        window.center()
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// Which tab the Settings window shows. (@State needs a macro plugin the command-line
/// toolchain lacks.)
final class SettingsTab: ObservableObject {
    enum Tab: String, CaseIterable { case general = "General", saving = "Saving", toolbar = "Toolbar", ai = "AI Tools", about = "About" }
    @Published var current: Tab = .general
}

/// Which "Copy for …" button was just pressed, so it can say "Copied".
final class CopiedNote: ObservableObject {
    static let shared = CopiedNote()
    @Published var which: String?

    func copy(_ text: String, as name: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        which = name
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in if self?.which == name { self?.which = nil } }
    }
}

struct SettingsView: View {
    @ObservedObject var note = CopiedNote.shared
    @ObservedObject var prefs: Preferences
    @ObservedObject var updates: UpdateChecker
    @ObservedObject var login: LoginItem
    @ObservedObject var permission: ScreenPermission
    @ObservedObject var tab: SettingsTab
    private let donationURL = URL(string: "https://www.paypal.com/donate/?hosted_button_id=FHGYWD46722JS")!

    var body: some View {
        VStack(spacing: 16) {
            tabSwitch
            switch tab.current {
            case .general: general
            case .saving: saving
            case .toolbar: toolbarTab
            case .ai: aiTools
            case .about: about
            }
        }
        .padding(20)
        .frame(width: 450)
        .foregroundStyle(Theme.text)
        .background(Theme.page)
        .onAppear { login.refresh(); permission.refresh() }
    }

    /// The same soft track and white pill as ServerHat's tab switch.
    private var tabSwitch: some View {
        HStack(spacing: 2) {
            ForEach(SettingsTab.Tab.allCases, id: \.self) { item in
                let selected = item == tab.current
                Button { tab.current = item } label: {
                    Text(item.rawValue)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(selected ? Theme.text : Theme.secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 24)
                        .background(Capsule().fill(selected ? Theme.card : Color.clear)
                            .shadow(color: .black.opacity(selected ? 0.12 : 0), radius: 1.5, y: 0.5))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Capsule().fill(Color.primary.opacity(0.07)))
        .frame(width: 420)
    }

    private func toggleCard(_ title: String, _ note: String, isOn: Binding<Bool>, problem: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: .semibold))
                    Text(note).font(.system(size: 11)).foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Toggle(title, isOn: isOn).toggleStyle(.switch).labelsHidden()
            }
            if let problem {
                Text(problem).font(.system(size: 11)).foregroundStyle(Theme.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.card(padding: 12)
    }

    private var general: some View {
        VStack(spacing: 10) {
            toggleCard("Show in menu bar", prefs.showMenuBarIcon
                       ? "Click the icon to open the panel."
                       : "Off: open CopyVista from Applications or Spotlight to show its panel. ⌘⇧2 still captures.",
                       isOn: $prefs.showMenuBarIcon)
            toggleCard("Open CopyVista at login", "Capture with ⌘⇧2 any time.",
                       isOn: Binding(get: { login.enabled }, set: { login.set($0) }), problem: login.problem)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Circle().fill(permission.granted ? Theme.green : Theme.orange).frame(width: 8, height: 8)
                    Text("Screen Recording").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text(permission.granted ? "Allowed" : "Not allowed")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(permission.granted ? Theme.green : Theme.orange)
                }
                Text("CopyVista needs it to see the screen you capture. Nothing leaves your Mac.")
                    .font(.system(size: 11)).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !permission.granted {
                    HStack(spacing: 8) {
                        Button("Request access") { CGRequestScreenCaptureAccess(); permission.refresh() }
                            .buttonStyle(TintButtonStyle(color: Theme.accent))
                        Button("Open System Settings") { permission.openSystemSettings() }
                            .buttonStyle(TintButtonStyle(color: Theme.accent))
                    }
                }
            }.card(padding: 12)

            HStack {
                Text("Appearance").font(.system(size: 13, weight: .semibold))
                Spacer()
                HStack(spacing: 6) {
                    ForEach(AppAppearance.allCases) { option in
                        Button(option.title) { prefs.appearance = option }
                            .buttonStyle(TintButtonStyle(color: prefs.appearance == option ? Theme.accent : Theme.secondary))
                    }
                }
            }.card(padding: 12)
        }
    }

    private var saving: some View {
        VStack(spacing: 10) {
            toggleCard("Name files with Apple Intelligence", AINamer.modelStatus, isOn: $prefs.useAI)
            toggleCard("Sort into folders by category", "Code, Web, Chat, Documents and so on, one folder each.", isOn: $prefs.sortByCategory)
            toggleCard("Also copy when saving", "Puts the image on the clipboard every time you Save.", isOn: $prefs.copyOnSave)

            VStack(alignment: .leading, spacing: 6) {
                Text("Save folder").font(.system(size: 13, weight: .semibold))
                Text(prefs.folderDisplay).font(.system(size: 11)).foregroundStyle(Theme.secondary)
                    .lineLimit(1).truncationMode(.middle)
                HStack(spacing: 8) {
                    Button("Choose…") { prefs.chooseFolder() }.buttonStyle(TintButtonStyle(color: Theme.accent))
                    Button("Open") {
                        try? FileManager.default.createDirectory(at: prefs.saveFolder, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(prefs.saveFolder)
                    }.buttonStyle(TintButtonStyle(color: Theme.accent))
                }
            }.card(padding: 12)

        }
    }

    /// A checkmark for everything that can be on the capture toolbar.
    private var toolbarTab: some View {
        VStack(spacing: 10) {
            itemCard("Drawing tools", ToolbarItem.tools)
            itemCard("Actions", ToolbarItem.actions)
            HStack {
                Text("Changes apply the next time you capture.").font(.system(size: 11)).foregroundStyle(Theme.secondary)
                Spacer()
                Button("Show all") { prefs.hiddenToolbarItems = [] }.buttonStyle(TintButtonStyle(color: Theme.accent))
            }.padding(.horizontal, 6)
        }
    }

    private func itemCard(_ title: String, _ items: [ToolbarItem]) -> some View {
        let half = (items.count + 1) / 2
        return VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 13, weight: .semibold))
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) { ForEach(Array(items.prefix(half))) { itemRow($0) } }
                    .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 8) { ForEach(Array(items.dropFirst(half))) { itemRow($0) } }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }.card(padding: 12)
    }

    private func itemRow(_ item: ToolbarItem) -> some View {
        Toggle(isOn: Binding(get: { prefs.isShown(item) }, set: { prefs.setShown(item, $0) })) {
            HStack(spacing: 6) {
                Image(systemName: item.symbol).frame(width: 16).foregroundStyle(Theme.accent)
                Text(item.title).font(.system(size: 12, weight: .medium))
            }
        }
        .toggleStyle(.checkbox)
        .disabled(item.isRequired)
        .help(item.isRequired ? "Always shown" : item.title)
    }

    private var aiTools: some View {
        VStack(spacing: 10) {
            mcpCard
            windowCard
            VStack(alignment: .leading, spacing: 6) {
                Text("What AI tools can do").font(.system(size: 13, weight: .semibold))
                Text("Search your screenshots by name, app, folder and the text in them, look at one, or ask you for a new one. They only see screenshots CopyVista saved, never other files, and never capture on their own.")
                    .font(.system(size: 11)).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }.card(padding: 12)
        }
    }

    /// Clean screenshots of an app's window, for an AI tool that asks. On by default; each app asks first.
    private var windowCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Let AI tools capture app windows").font(.system(size: 13, weight: .semibold))
                    Text("An AI tool can ask for a clean screenshot of one app's window, with no desktop or cursor, for a website or docs. You are asked before each app unless you choose Always allow.")
                        .font(.system(size: 11)).foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Toggle("Let AI tools capture app windows", isOn: $prefs.windowCaptureEnabled).toggleStyle(.switch).labelsHidden()
            }
            if !prefs.alwaysAllowedApps.isEmpty {
                Text("Always allowed").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.secondary)
                ForEach(prefs.alwaysAllowedApps, id: \.self) { bundle in
                    HStack {
                        Text(appName(bundle)).font(.system(size: 12, weight: .medium))
                        Spacer()
                        Button("Remove") { prefs.alwaysAllowedApps.removeAll { $0 == bundle } }
                            .buttonStyle(TintButtonStyle(color: Theme.red))
                    }
                }
            }
        }.card(padding: 12)
    }

    private func appName(_ bundleID: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.deletingPathExtension().lastPathComponent ?? bundleID
    }

    private var mcpCommand: String {
        "'" + (Bundle.main.executablePath ?? "/Applications/CopyVista.app/Contents/MacOS/CopyVista") + "' --mcp"
    }

    /// On by default, but an AI tool still has to be connected with the command below, and the switch turns it off.
    private var mcpCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Let AI tools see my screenshots").font(.system(size: 13, weight: .semibold))
                    Text("Claude Code, Codex and other MCP apps can search your screenshots by what they show and look at them. They can also ask you for one; you pick the area and can cancel.")
                        .font(.system(size: 11)).foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Toggle("Let AI tools see my screenshots", isOn: $prefs.mcpEnabled).toggleStyle(.switch).labelsHidden()
            }
            Text("Copy the command and paste it in Terminal once. The switch is on by default; turn it off any time.")
                .font(.system(size: 11)).foregroundStyle(Theme.secondary)
            HStack(spacing: 8) {
                Button(note.which == "claude" ? "Copied ✓" : "Copy for Claude Code") {
                    note.copy("claude mcp add --scope user copyvista -- \(mcpCommand)", as: "claude")
                }.buttonStyle(TintButtonStyle(color: Theme.accent))
                Button(note.which == "codex" ? "Copied ✓" : "Copy for Codex") {
                    note.copy("codex mcp add copyvista -- \(mcpCommand)", as: "codex")
                }.buttonStyle(TintButtonStyle(color: Theme.accent))
            }
        }.card(padding: 12)
    }

    private var about: some View {
        VStack(spacing: 10) {
            VStack(spacing: 10) {
                if let url = Bundle.main.url(forResource: "CopyVistaIcon", withExtension: "png"), let icon = NSImage(contentsOf: url) {
                    Image(nsImage: icon).resizable().scaledToFit().frame(width: 84, height: 84)
                }
                Text("CopyVista").font(.system(size: 20, weight: .bold))
                Text("Capture it. Mark it up. Find it later.").font(.system(size: 13, weight: .medium))
                Text("Version \(updates.currentVersion) · Part of GuruHat")
                    .font(.system(size: 12)).foregroundStyle(Theme.secondary)
                if let update = updates.available {
                    Link("Download CopyVista \(update.version) ›", destination: update.page)
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.accent)
                }
            }
            .frame(maxWidth: .infinity).multilineTextAlignment(.center)
            .padding(.vertical, 18).card(padding: 14)

            VStack(alignment: .leading, spacing: 6) {
                Text("Free and private").font(.system(size: 13, weight: .semibold))
                Text("Free and open source (MIT). Screenshots are read and named on this Mac by Apple's on-device models. No accounts, no cloud, no analytics.")
                    .font(.system(size: 11)).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }.card(padding: 12)

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Support CopyVista").font(.system(size: 13, weight: .semibold))
                    Text("Donations keep GuruHat apps free. Thank you!").font(.system(size: 11)).foregroundStyle(Theme.secondary)
                }
                Spacer()
                Link(destination: donationURL) { Label("Donate", systemImage: "heart.fill") }
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.accent)
            }.card(padding: 12)
        }
    }
}
