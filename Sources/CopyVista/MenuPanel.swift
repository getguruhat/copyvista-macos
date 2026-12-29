import AppKit
import Combine
import SwiftUI

struct MenuActions {
    var capture: () -> Void
    var settings: () -> Void
    var quit: () -> Void
}

/// The menu-bar icon and the card panel that drops from it, like ServerHat's.
final class MenuController: NSObject {
    private var item: NSStatusItem?
    private let panel: MenuPanel
    private let hosting: MenuHostingView
    private var watchers: Set<AnyCancellable> = []
    private var outsideClicks: Any?

    init(updates: UpdateChecker, actions: MenuActions) {
        var closeMenu: () -> Void = {}
        let wrapped = MenuActions(
            capture: { closeMenu(); actions.capture() },
            settings: { closeMenu(); actions.settings() },
            quit: actions.quit)
        hosting = MenuHostingView(rootView: MenuContent(prefs: .shared, recents: .shared, updates: updates, actions: wrapped))
        panel = MenuPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 200),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        super.init()
        closeMenu = { [weak self] in self?.close() }

        panel.contentView = hosting
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.onEscape = { [weak self] in self?.close() }
        hosting.onResize = { [weak self] in self?.fit() }

        Preferences.shared.$showMenuBarIcon
            .receive(on: DispatchQueue.main)
            .sink { [weak self] show in self?.setIconVisible(show) }
            .store(in: &watchers)

        // Settings, alerts and the capture overlay sit below the menu's level, so it gets out of their way.
        NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)
            .sink { [weak self] note in
                guard let self, (note.object as? NSWindow) !== self.panel else { return }
                self.close()
            }.store(in: &watchers)
    }

    /// Adds or removes the menu-bar icon. Without it the panel still opens when the app is opened.
    private func setIconVisible(_ visible: Bool) {
        if visible, item == nil {
            let new = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            let image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "CopyVista")
            image?.isTemplate = true
            new.button?.image = image
            new.button?.toolTip = "CopyVista — ⌘⇧2"
            new.button?.target = self
            new.button?.action = #selector(toggle)
            item = new
        } else if !visible, let old = item {
            close()
            NSStatusBar.system.removeStatusItem(old)
            item = nil
        }
    }

    @objc private func toggle() { panel.isVisible ? close() : show() }

    /// Opens the panel under the menu-bar icon, or at the top right of the screen when the icon is off.
    func show() {
        if panel.isVisible { panel.makeKey(); return }
        RecentShots.shared.prune()
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        let button = item?.button
        if let button, let buttonWindow = button.window {
            let anchor = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
            let screen = (buttonWindow.screen ?? NSScreen.main)?.visibleFrame ?? .zero
            let x = min(max(anchor.midX - size.width / 2, screen.minX + 8), screen.maxX - size.width - 8)
            panel.setFrame(NSRect(x: x, y: anchor.minY - 6 - size.height, width: size.width, height: size.height), display: true)
        } else {
            let screen = (NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main)?.visibleFrame ?? .zero
            panel.setFrame(NSRect(x: screen.maxX - size.width - 12, y: screen.maxY - size.height - 6,
                                  width: size.width, height: size.height), display: true)
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.orderFrontRegardless()
        panel.makeKey()
        button?.highlight(true)
        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.close()
        }
    }

    func close() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        item?.button?.highlight(false)
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        outsideClicks = nil
    }

    /// Resizes the open panel to its content, keeping the top edge where it is.
    private func fit() {
        guard panel.isVisible else { return }
        DispatchQueue.main.async { [self] in
            hosting.layoutSubtreeIfNeeded()
            let size = hosting.fittingSize
            var frame = panel.frame
            guard abs(frame.height - size.height) > 0.5 || abs(frame.width - size.width) > 0.5 else { return }
            frame.origin.y = frame.maxY - size.height
            frame.origin.x = frame.midX - size.width / 2
            frame.size = size
            panel.setFrame(frame, display: true)
        }
    }
}

final class MenuHostingView: NSHostingView<MenuContent> {
    var onResize: (() -> Void)?
    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        onResize?()
    }
}

/// A borderless panel that can take clicks and Escape without activating the app.
final class MenuPanel: NSPanel {
    var onEscape: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onEscape?() }
}

struct MenuContent: View {
    @ObservedObject var prefs: Preferences
    @ObservedObject var recents: RecentShots
    @ObservedObject var updates: UpdateChecker
    let actions: MenuActions

    var body: some View {
        VStack(spacing: 10) {
            header
            captureCard
            recentCard
            if let update = updates.available {
                Button { updates.open() } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.down.circle.fill").font(.system(size: 18)).foregroundStyle(Theme.accent)
                        Text("CopyVista \(update.version) is available").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.secondary)
                    }.card(padding: 12)
                }.buttonStyle(.plain)
            }
        }
        .padding(12)
        .frame(width: 360)
        .foregroundStyle(Theme.text)
        .background(Theme.page)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var header: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "camera.viewfinder").font(.system(size: 13)).foregroundStyle(Theme.accent)
                Text("CopyVista").font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 4)
                Text("⌘ ⇧ 2").font(.system(size: 12, weight: .semibold, design: .rounded)).foregroundStyle(Theme.secondary)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 30)
            .background(Capsule().fill(Theme.card))
            .overlay(Capsule().strokeBorder(Theme.stroke))

            Button(action: actions.settings) { Image(systemName: "gearshape") }
                .buttonStyle(CircleButtonStyle(size: 30, fill: Theme.card))
                .overlay(Circle().strokeBorder(Theme.stroke))
                .help("Settings and About").accessibilityLabel("Settings")

            Button(action: actions.quit) { Image(systemName: "power") }
                .buttonStyle(CircleButtonStyle(size: 30, fill: Theme.card))
                .overlay(Circle().strokeBorder(Theme.stroke))
                .help("Quit CopyVista").accessibilityLabel("Quit CopyVista")
        }
    }

    private var captureCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: actions.capture) {
                HStack(spacing: 8) {
                    Image(systemName: "viewfinder")
                    Text("Capture Area")
                }
            }.buttonStyle(PillButtonStyle(color: Theme.accent))

            toggle("Name files with Apple Intelligence", AINamer.modelStatus, isOn: $prefs.useAI)
            toggle("Sort into folders by category", "In \(prefs.folderDisplay)", isOn: $prefs.sortByCategory)
        }
        .card(padding: 12)
    }

    private func toggle(_ title: String, _ note: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(note).font(.system(size: 11)).foregroundStyle(Theme.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 4)
            Toggle(title, isOn: isOn).toggleStyle(.switch).labelsHidden()
        }
    }

    @ViewBuilder private var recentCard: some View {
        if recents.items.isEmpty {
            HStack(spacing: 12) {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 42, height: 42)
                    .background(Circle().fill(Theme.accent.opacity(0.13)))
                VStack(alignment: .leading, spacing: 2) {
                    Text("No screenshots yet").font(.system(size: 15, weight: .semibold))
                    Text("Press ⌘⇧2, drag over anything, draw on it, then Save.")
                        .font(.system(size: 12)).foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }.card(padding: 12)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Recent").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.secondary)
                    Spacer()
                    Button("Open folder") {
                        try? FileManager.default.createDirectory(at: prefs.saveFolder, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(prefs.saveFolder)
                    }.buttonStyle(TintButtonStyle(color: Theme.accent))
                }.padding(.bottom, 8)
                ForEach(Array(recents.items.enumerated()), id: \.element.id) { index, item in
                    Rectangle().fill(Theme.stroke).frame(height: 1)
                    RecentRow(item: item)
                }
            }.card(padding: 12)
        }
    }
}

struct RecentRow: View {
    let item: RecentShots.Item

    var body: some View {
        Button { NSWorkspace.shared.activateFileViewerSelecting([item.url]) } label: {
            HStack(spacing: 10) {
                Group {
                    if let image = NSImage(contentsOf: item.url) {
                        Image(nsImage: image).resizable().scaledToFill()
                    } else {
                        Color.clear
                    }
                }
                .frame(width: 40, height: 40)
                .background(Theme.control)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.url.deletingPathExtension().lastPathComponent)
                        .font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.tail)
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(Theme.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.accent)
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
        .help("Show in Finder")
    }

    private var subtitle: String {
        let when = RelativeDateTimeFormatter().localizedString(for: item.date, relativeTo: Date())
        let folder = item.url.deletingLastPathComponent().lastPathComponent
        return "\(folder) · \(when)"
    }
}
