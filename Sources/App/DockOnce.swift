import ServiceManagement
import Sparkle
import SwiftUI

@main @MainActor enum DockOnceApp {
    static func main() {
        let app = NSApplication.shared
        let lifecycle = Lifecycle()
        app.delegate = lifecycle
        withExtendedLifetime(lifecycle) { app.run() }
    }
}

// Build the menu only when requested. Items retain their action, never the menu.
@MainActor private final class MenuAction: NSObject {
    private let performAction: () -> Void
    init(_ performAction: @escaping () -> Void) { self.performAction = performAction }
    @objc func run() { performAction() }
}

@MainActor extension NSMenu {
    @discardableResult
    fileprivate func action(
        _ title: String, key: String = "", enabled: Bool = true, _ handler: @escaping () -> Void
    ) -> NSMenuItem {
        let action = MenuAction(handler)
        let item = addItem(withTitle: title, action: #selector(MenuAction.run), keyEquivalent: key)
        item.representedObject = action
        item.target = action
        item.isEnabled = enabled
        return item
    }
    fileprivate func heading(_ title: String) {
        addItem(withTitle: title, action: nil, keyEquivalent: "").isEnabled = false
    }
    fileprivate func child(_ title: String, symbol: String? = nil) -> NSMenu {
        let item = addItem(withTitle: title, action: nil, keyEquivalent: "")
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        let menu = NSMenu(title: title)
        menu.autoenablesItems = false
        item.submenu = menu
        return menu
    }
}

extension Lifecycle {
    private func installWindowCommands() {
        guard NSApp.mainMenu == nil else { return }
        let main = NSMenu()
        let app = main.child("DockOnce")
        app.action(String(localized: "Über DockOnce")) { NSApp.orderFrontStandardAboutPanel(nil) }
        app.action(String(localized: "Einstellungen …"), key: ",") { [weak self] in self?.openPreferences() }
        app.addItem(.separator())
        app.action(String(localized: "DockOnce beenden"), key: "q") { NSApp.terminate(nil) }
        let edit = main.child(String(localized: "Bearbeiten"))
        edit.autoenablesItems = true
        for (title, selector, key) in [
            (String(localized: "Widerrufen"), "undo:", "z"), (String(localized: "Wiederholen"), "redo:", "Z"),
            (String(localized: "Ausschneiden"), "cut:", "x"), (String(localized: "Kopieren"), "copy:", "c"),
            (String(localized: "Einsetzen"), "paste:", "v"),
            (String(localized: "Alles auswählen"), "selectAll:", "a"),
        ] { edit.addItem(withTitle: title, action: Selector(selector), keyEquivalent: key) }
        let windows = main.child(String(localized: "Fenster"))
        windows.autoenablesItems = true
        windows.addItem(
            withTitle: String(localized: "Schließen"), action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: "w")
        NSApp.windowsMenu = windows
        NSApp.mainMenu = main
    }

    private func setSymbolVisible(_ visible: Bool) {
        if !visible {
            if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
            statusItem = nil
            return
        }
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let icon =
            NSImage(named: "DockOnce-D2Template")
            ?? NSImage(systemSymbolName: "folder.fill", accessibilityDescription: "DockOnce")
        icon?.isTemplate = true
        item.button?.image = icon
        item.button?.setAccessibilityLabel("DockOnce")
        item.button?.toolTip = "DockOnce"
        item.button?.target = self
        item.button?.action = #selector(statusClick(_:))
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        statusItem = item
    }

    @objc private func statusClick(_ button: NSStatusBarButton) {
        guard NSApp.currentEvent?.type == .rightMouseUp else {
            // Focus only once the status bar has finished tracking the click.
            DispatchQueue.main.async { [weak self] in self?.show(fromStatusItem: true) }
            return
        }
        showStatusMenu(NSMenu(), button: button)
    }

    private func showStatusMenu(_ menu: NSMenu, button: NSStatusBarButton) {
        guard let item = statusItem, item.menu == nil else { return }
        menu.autoenablesItems = false
        populateMenu(menu)
        // Let AppKit anchor and track the menu on the clicked display.
        item.menu = menu
        defer { item.menu = nil }
        button.performClick(nil)
    }

    func populateMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let model = self.model
        model.refresh()
        menu.heading(String(localized: "\(model.connected) von \(model.items.count) Freigaben verbunden"))
        if model.readOnly { menu.heading(Issue.configuration.message) }
        menu.addItem(.separator())
        for s in model.items {
            let sub = menu.child(s.label + " – " + model.label(s), symbol: model.statusIcon(s))
            sub.heading(s.target.host + " / " + s.target.share)
            if let date = model.next[s.id] {
                sub.heading(
                    String(localized: "Nächster Versuch um \(date.formatted(date: .omitted, time: .standard))"))
            }
            if model.mounted(s) != nil {
                sub.action(String(localized: "Im Finder öffnen")) { model.open(s) }
                if model.stage(s) == .uncertain {
                    sub.action(String(localized: "Status prüfen")) { model.check(s) }
                }
                sub.action(String(localized: "Trennen"), enabled: model.stage(s) != .disconnecting) {
                    model.pause(s, unmount: true)
                }
            } else if [.connecting, .queued].contains(model.stage(s)) {
                sub.action(String(localized: "Versuch abbrechen")) { model.pause(s) }
            } else if !model.isBlocked(s) {
                sub.action(
                    model.next[s.id] != nil
                        ? String(localized: "Jetzt versuchen") : String(localized: "Verbinden")
                ) { model.connect(s) }
                if model.next[s.id] != nil || model.stage(s) == .waiting {
                    sub.action(String(localized: "Automatik pausieren")) { model.pause(s) }
                }
            }
            sub.addItem(.separator())
            sub.action(
                model.isBlocked(s)
                    ? String(localized: "Zugangsdaten ändern …") : String(localized: "Bearbeiten …")
            ) { model.edit(s) }
        }
        if !model.items.isEmpty {
            menu.addItem(.separator())
            menu.action(String(localized: "Alle verbinden")) { model.all() }
            menu.action(
                model.config.suspended
                    ? String(localized: "Automatik fortsetzen") : String(localized: "Automatik pausieren")
            ) {
                model.suspend(!model.config.suspended)
            }
        }
        menu.action(String(localized: "Freigabe hinzufügen …"), enabled: !model.readOnly) { model.edit() }
        menu.addItem(.separator())
        menu.action(String(localized: "Über DockOnce")) {
            NSApp.activate()
            NSApp.orderFrontStandardAboutPanel(nil)
        }
        menu.action(String(localized: "Freigaben …")) { model.window() }
        menu.action(String(localized: "Einstellungen …"), key: ",") { [weak self] in self?.openPreferences() }
        menu.addItem(.separator())
        menu.action(String(localized: "DockOnce beenden"), key: "q") { NSApp.terminate(nil) }
    }
}

@MainActor final class Lifecycle: NSObject, NSApplicationDelegate, NSToolbarDelegate, NSWindowDelegate {
    func windowDidEndSheet(_ notification: Notification) {
        model.resumeUpdateWhenReady()
    }

    func windowWillClose(_ notification: Notification) {
        guard let win = notification.object as? NSWindow else { return }
        if win === panel {
            model.selection = nil
            model.closeFinderAccess()
            panel = nil
        }
    }

    private var notifications: NotificationService?
    private var statusItem: NSStatusItem?
    private let settingsID = NSToolbarItem.Identifier("DockOnce.settings")
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        model.items.isEmpty ? [.flexibleSpace, settingsID] : [.sidebarTrackingSeparator, .flexibleSpace, settingsID]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.sidebarTrackingSeparator, .flexibleSpace, settingsID]
    }
    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard id == settingsID else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = String(localized: "Einstellungen")
        item.toolTip = String(localized: "Einstellungen (⌘,)")
        item.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: item.label)
        item.isBordered = true
        item.target = self
        item.action = #selector(openPreferences)
        return item
    }
    @objc private func openPreferences() {
        show()
        guard panel?.attachedSheet == nil, model.editor == nil else { return }
        model.showingSettings = true
    }
    private var panel: NSWindow?
    let model = Coordinator.shared
    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
            if CommandLine.arguments.contains("--self-check") {
                Task { await selfCheck() }
                return
            }
        #endif
        notifications = NotificationService()
        notifications?.install(on: model)
        model.showWindow = { [weak self] in self?.show() }
        setSymbolVisible(UserDefaults.standard.object(forKey: "showSymbol") as? Bool ?? true)
        model.start()
        let defaults = UserDefaults.standard
        let firstLaunch = !defaults.bool(forKey: "welcomed")
        let event = NSAppleEventManager.shared().currentAppleEvent
        let isLogin =
            event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
            == OSType(keyAELaunchedAsLogInItem)
        let background = isLogin || CommandLine.arguments.contains("--background")
        if model.needsInitialLoginRegistration(defaults) { model.setLogin(true) }
        if firstLaunch || !background
            || CommandLine.arguments.contains("--settings")
        {
            defaults.set(true, forKey: "welcomed")
            show()
        }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return false
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) { model.stop() }
    func show(fromStatusItem: Bool = false) {
        installWindowCommands()
        if panel == nil {
            let split = NSSplitViewController()
            split.splitView.isVertical = true
            let sidebar = NSHostingController(rootView: SidebarPane(model: model))
            sidebar.sizingOptions = []
            let leading = NSSplitViewItem(sidebarWithViewController: sidebar)
            leading.canCollapse = false
            leading.minimumThickness = 304
            leading.maximumThickness = 460
            leading.preferredThicknessFraction = 0.39
            leading.allowsFullHeightLayout = true
            if !model.items.isEmpty { split.addSplitViewItem(leading) }
            let content = NSHostingController(rootView: SharesView(model: model, visibilityChanged: { [weak self] in self?.setSymbolVisible($0) }) { [weak split] empty in
                guard let split, let bar = split.view.window?.toolbar else { return }
                let visible = split.splitViewItems.first === leading
                if empty && visible {
                    if let index = bar.items.firstIndex(where: { $0.itemIdentifier == .sidebarTrackingSeparator }) {
                        bar.removeItem(at: index)
                    }
                    split.removeSplitViewItem(leading)
                } else if !empty && !visible {
                    split.insertSplitViewItem(leading, at: 0)
                    bar.insertItem(withItemIdentifier: .sidebarTrackingSeparator, at: 0)
                }
            })
            content.sizingOptions = []
            let detail = NSSplitViewItem(viewController: content)
            detail.minimumThickness = 470
            split.addSplitViewItem(detail)
            let win = NSWindow(contentViewController: split)
            win.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            win.contentMinSize = NSSize(width: 780, height: 430)
            win.setContentSize(NSSize(width: 866, height: 548))
            win.isReleasedWhenClosed = false
            win.delegate = self
            win.title = "DockOnce"
            let bar = NSToolbar(identifier: "DockOnce.shares")
            bar.delegate = self
            bar.displayMode = .iconOnly
            win.toolbarStyle = .unified
            win.toolbar = bar
            win.setFrameAutosaveName("DockOncePreferences")
            win.center()
            model.sharesWindow = win
            panel = win
        }
        model.login = SMAppService.mainApp.status
        if let panel {
            if panel.isMiniaturized { panel.deminiaturize(nil) }
            panel.makeKeyAndOrderFront(nil)
            if fromStatusItem {
                // A direct click explicitly requests foreground focus for this accessory app.
                NSApp.activate(ignoringOtherApps: true)
            } else {
                NSApp.activate()
            }
            (panel.attachedSheet ?? panel).makeKey()
        }
        notifications?.requestIfNeeded()
        model.refresh()
    }
    #if DEBUG
        private final class MenuProbe: NSObject, NSMenuDelegate {
            var opened = false
            func menuWillOpen(_ menu: NSMenu) {
                opened = true
                menu.perform(#selector(NSMenu.cancelTracking), with: nil, afterDelay: 0.05, inModes: [.eventTracking])
            }
        }

        func selfCheck() async {
            let menu = NSMenu()
            menu.autoenablesItems = false
            populateMenu(menu)
            let count = menu.numberOfItems
            populateMenu(menu)
            guard count == menu.numberOfItems,
                menu.item(withTitle: String(localized: "Einstellungen …"))?.target != nil
            else {
                exit(1)
            }
            var invoked = false
            menu.action("Test") { invoked = true }
            menu.performActionForItem(at: menu.numberOfItems - 1)
            guard invoked else { exit(1) }
            print("PASS lazy menu creation, refresh and action delivery")
            setSymbolVisible(true)
            guard let button = statusItem?.button else { exit(1) }
            statusClick(button)
            do {
                try await Diagnostics.until { NSApp.isActive && self.panel?.isKeyWindow == true }
                let probe = MenuProbe()
                menu.delegate = probe
                showStatusMenu(menu, button: button)
                guard probe.opened, statusItem?.menu == nil, button.action == #selector(statusClick(_:))
                else { print("FAIL native status menu", probe.opened); exit(1) }
                print("PASS native status menu and restored button action")
                panel?.orderOut(nil)
                statusClick(button)
                try await Diagnostics.until { NSApp.isActive && self.panel?.isKeyWindow == true }
                print("PASS status action activates new and hidden window")
            } catch { print("FAIL status focus", error); exit(1) }
            panel?.close()
            setSymbolVisible(false)
            guard statusItem == nil else { exit(1) }
            _ = applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
            guard panel?.isVisible == true,
                panel?.toolbar?.items.contains(where: { $0.itemIdentifier == settingsID }) == true
            else { exit(1) }
            guard let split = panel?.contentViewController as? NSSplitViewController,
                split.splitViewItems.count == 1, let detail = split.splitViewItems.last,
                let toolbar = panel?.toolbar else { exit(1) }
            do {
                let sample = Share(target: try Target.parse("test.invalid/Photos"), name: "", account: nil,
                    onStart: false, reconnect: false)
                for _ in 0..<2 {
                    model.config.items = [sample]
                    try await Diagnostics.until {
                        split.splitViewItems.count == 2 && toolbar.items.first?.itemIdentifier == .sidebarTrackingSeparator
                    }
                    model.config.items = []
                    try await Diagnostics.until {
                        split.splitViewItems.count == 1 && toolbar.items.first?.itemIdentifier != .sidebarTrackingSeparator
                    }
                    split.view.layoutSubtreeIfNeeded()
                    guard abs(detail.viewController.view.bounds.width - split.view.bounds.width) < 1,
                        toolbar.items.contains(where: { $0.itemIdentifier == settingsID }) else { exit(1) }
                }
                print("PASS full-width welcome, first share and last removal")
            } catch { print("FAIL sidebar transition", error); exit(1) }
            panel?.close()
            openPreferences()
            do {
                try await Diagnostics.until { self.panel?.attachedSheet?.isVisible == true }
                guard statusItem == nil else { exit(1) }
                guard let settings = panel?.attachedSheet else { exit(1) }
                var checks = 0
                model.performUpdateCheck { checks += 1 }
                model.cancelDeferredRelaunch()
                try await Task.sleep(for: .milliseconds(50))
                guard checks == 1, model.showingSettings, panel?.attachedSheet === settings,
                    settings.isVisible else { exit(1) }
                print("PASS update check and cancellation keep settings open")
                var installs = 0
                guard model.deferRelaunchIfNeeded({
                    guard self.panel?.attachedSheet == nil else { exit(1) }
                    installs += 1
                }) else { exit(1) }
                try await Diagnostics.until { installs == 1 }
                model.isSaving = true
                model.editor = EditorID(share: nil)
                guard model.deferRelaunchIfNeeded({ installs += 1 }) else { exit(1) }
                model.editor = nil
                try await Task.sleep(for: .milliseconds(50))
                guard installs == 1, model.waitingToRelaunch else { exit(1) }
                model.isSaving = false
                model.resumeUpdateWhenReady()
                try await Diagnostics.until { installs == 2 }
                model.isSaving = true
                guard model.deferRelaunchIfNeeded({ installs += 1 }) else { exit(1) }
                model.cancelDeferredRelaunch()
                model.isSaving = false
                try await Task.sleep(for: .milliseconds(50))
                guard installs == 2, !model.waitingToRelaunch else { exit(1) }
                print("PASS update relaunch after settings, editing, saving, duplicate events and abort")
            } catch { print("FAIL settings sheet"); exit(1) }
            panel?.close()
            guard panel == nil else { exit(1) }
            print("PASS hidden status item, reopen, gear, preferences and window release")
            let id = UUID()
            let probe = DOShares()
            let status = probe.read(
                server: "127.0.0.1:65534", username: nil, domain: nil, password: nil)
            print("SMB enumeration probe:", status)
            guard status != 0, status != ENOTSUP else { exit(1) }
            let target = "smb://test.invalid"
            do {
                try await model.vault.insert(
                    Secret(server: target, user: "Test", password: id.uuidString), id: id)
                let saved = try await model.vault.read(id, server: target)
                guard saved.password == id.uuidString else { throw Issue.account }
                do {
                    _ = try await model.vault.read(id, server: "smb://other.invalid")
                    throw Issue.address
                } catch Issue.account {}
                try await model.vault.remove(id)
                guard NSImage(named: "DockOnce-D2Template") != nil else { throw Issue.configuration }
                try await Diagnostics.verify()
                let loopback = try Target.parse("smb://127.0.0.1:65534/DockOnce-Test")
                do {
                    _ = try await Mount().run(loopback, secret: nil)
                    throw Issue.configuration
                } catch let failure as Issue {
                    print("Local negative NetFS probe:", failure)
                    if failure == .configuration { throw failure }
                }
                print("PASS Keychain insert/read/host binding/delete, D2 resource")
                model.state[UUID()] = .disconnecting
                guard !model.deferRelaunchIfNeeded({ exit(1) }) else { exit(1) }
                print("PASS pending network activity permits termination")
                openPreferences()
                try await Diagnostics.until { self.panel?.attachedSheet?.isVisible == true }
                guard model.deferRelaunchIfNeeded({
                    guard self.panel?.attachedSheet == nil else { exit(1) }
                    print("PASS update termination from open settings")
                    NSApp.terminate(nil)
                    exit(1)
                }) else { exit(1) }
                try await Task.sleep(for: .seconds(4))
                exit(1)
            } catch {
                try? await model.vault.remove(id)
                print("FAIL \(error.localizedDescription)")
                exit(1)
            }
        }
    #endif
}
private struct SidebarPane: View {
    @Bindable var model: Coordinator
    var body: some View {
        VStack(spacing: 0) {
            ShareSidebar(
                rows: model.items.map { share in
                    ShareSidebar.Row(id: share.id, name: share.label, server: share.target.server,
                        deviceName: model.icons.name(for: share.target.server) ?? model.mounted(share)?.service
                            ?? String(share.target.server.dropFirst(6)),
                        symbol: model.statusIcon(share), connected: model.stage(share) == .online,
                        deviceModel: model.icons.code(for: share.target.server), statusLabel: model.label(share))
                }, selection: model.selection, dragURL: model.authorizedDragURL
            ) { model.selection = $0 }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 2) {
                sidebarAction(String(localized: "Freigabe hinzufügen"), symbol: "plus") {
                    model.edit()
                }
                sidebarAction(String(localized: "Freigabe entfernen"), symbol: "minus") {
                    model.pendingRemoval = model.selectedShare
                }
                .disabled(model.selectedShare == nil)
                Spacer()
                sidebarAction(String(localized: "Status prüfen"), symbol: "arrow.clockwise") {
                    model.refresh(resume: true)
                }
            }
            .disabled(model.isSaving || model.readOnly)
            .labelStyle(.iconOnly).buttonStyle(.borderless)
            .padding(.horizontal, 6).padding(.vertical, 4)
            .overlay(alignment: .top) { Divider().padding(.horizontal, 10) }
        }
    }

    private func sidebarAction(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .help(title)
    }
}

struct SharesView: View {
    @Bindable var model: Coordinator
    let visibilityChanged: (Bool) -> Void
    let updateSidebar: (Bool) -> Void

    var body: some View {
        VStack(spacing: 0) {
            shares
            if let message = model.problem {
                HStack {
                    Label(message, systemImage: "exclamationmark.triangle")
                    Spacer()
                    Button("OK") { model.problem = nil }
                }.padding()
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) {
                _ in
                model.login = SMAppService.mainApp.status
            }
            .onChange(of: model.items.isEmpty) { _, empty in updateSidebar(empty) }
            .task(id: Set(model.items.map(\.target.server))) {
                await model.icons.lookup(Set(model.items.map(\.target.server)))
            }
            .task(id: model.restoreRequests) { await model.restoreAccess() }
            .sheet(isPresented: $model.showingSettings, onDismiss: model.resumeUpdateWhenReady) {
                AppSettings(model: model, visibilityChanged: visibilityChanged)
            }
            .sheet(item: $model.editor, onDismiss: model.resumeUpdateWhenReady) { item in
                Editor(model: model, original: item.share)
            }
            .alert(
                String(localized: "Freigabe entfernen?"),
                isPresented: Binding(get: { model.pendingRemoval != nil }, set: { if !$0 { model.pendingRemoval = nil } }), presenting: model.pendingRemoval
            ) { s in
                if let a = s.account, model.items.filter({ $0.account == a }).count == 1 {
                    Button(String(localized: "Freigabe und Zugangsdaten entfernen"), role: .destructive) {
                        model.remove(s, delete: true)
                    }
                }
                Button(String(localized: "Nur Freigabe entfernen"), role: .destructive) {
                    model.remove(s, delete: false)
                }
                Button(String(localized: "Abbrechen"), role: .cancel) {}
            } message: { s in
                Text(
                    String(
                        localized:
                            "„\(s.label)“ wird nicht mehr verwaltet. Bestehende Verbindungen und Dateien bleiben erhalten."
                    )
                )
            }
    }
    @ViewBuilder var shares: some View {
        if model.items.isEmpty {
            VStack(spacing: 13) {
                Spacer()
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 88, height: 88)
                Text(String(localized: "Willkommen bei DockOnce")).font(.title2.bold())
                Text(
                    String(
                        localized:
                            "Verbinde Ordner von deinem NAS oder einem anderen Mac.\nDockOnce stellt die Verbindung bei Bedarf wieder her."
                    )
                )
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
                Button(String(localized: "Freigabe hinzufügen …")) { model.edit() }.buttonStyle(
                    .borderedProminent
                ).controlSize(
                    .large
                ).disabled(model.readOnly)
                Spacer()
            }.frame(maxWidth: .infinity)
        } else if let selected = model.selectedShare {
            details(selected)
        } else {
            VStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 88, height: 88).accessibilityHidden(true)
                Text(String(localized: "Wähle eine Freigabe in der Seitenleiste aus."))
                    .font(.headline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
    func details(_ s: Share) -> some View {
        Form {
            Section {
                HStack {
                    ServerIcon(image: model.icons.image(for: s.target.server),
                        fallback: "externaldrive.connected.to.line.below")
                    Text(s.label).font(.headline)
                    Spacer()
                    Button(String(localized: "Bearbeiten …")) { model.edit(s) }
                }
                LabeledContent(
                    String(localized: "Adresse"),
                    value: s.target.url.absoluteString.removingPercentEncoding ?? s.target.key
                ).textSelection(.enabled)
                LabeledContent(
                    String(localized: "Konto"),
                    value: s.account.map { model.users[$0] ?? String(localized: "Gespeichertes Konto") }
                        ?? String(localized: "Gast"))
                LabeledContent(String(localized: "Status"), value: model.label(s))
                if case .failed(let issue) = model.stage(s), issue.message != model.label(s) {
                    Text(issue.message).foregroundStyle(.secondary)
                }
                if let date = model.next[s.id] {
                    LabeledContent(
                        String(localized: "Nächster Versuch"),
                        value: date.formatted(date: .omitted, time: .standard))
                }
                HStack {
                    if model.mounted(s) != nil {
                        if model.stage(s) == .uncertain {
                            Button(String(localized: "Status prüfen")) { model.check(s) }
                        }
                        Button(String(localized: "Im Finder öffnen")) { model.open(s) }.buttonStyle(
                            .borderedProminent)
                        Button(String(localized: "Trennen")) { model.pause(s, unmount: true) }.disabled(
                            model.stage(s) == .disconnecting)
                    } else if model.isBlocked(s) {
                        Button(String(localized: "Zugangsdaten ändern …")) { model.edit(s) }
                    } else if [.connecting, .queued].contains(model.stage(s)) {
                        Button(String(localized: "Abbrechen")) { model.pause(s) }
                    } else {
                        Button(String(localized: "Verbinden")) { model.connect(s) }.buttonStyle(
                            .borderedProminent)
                        if model.next[s.id] != nil || model.stage(s) == .waiting {
                            Button(String(localized: "Pausieren")) { model.pause(s) }
                        }
                    }
                }
            }
            Section(String(localized: "Automatik")) {
                ConnectionSwitches(
                    onStart: Binding(
                        get: { model.lookup(s.id)?.onStart ?? false },
                        set: { model.setAutomation(s.id, onStart: $0) }
                    ),
                    reconnect: Binding(
                        get: { model.lookup(s.id)?.reconnect ?? false },
                        set: { model.setAutomation(s.id, reconnect: $0) }
                    )
                )
                .disabled(model.readOnly || model.isSaving)
                if model.config.suspended { Text(String(localized: "Automatik für alle Freigaben pausiert.")) }
                if model.config.paused.contains(s.id) {
                    Text(
                        String(localized: "Bis zur nächsten Anmeldung pausiert. „Verbinden“ hebt die Pause auf."))
                }
            }
        }.formStyle(.grouped)
    }
}
struct AppSettings: View {
    let model: Coordinator
    let visibilityChanged: (Bool) -> Void
    @AppStorage("showSymbol") var showSymbol = true
    @State private var updateAuto = false
    @State private var updateInstall = false
    @State private var removeCredential: UUID?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(String(localized: "Einstellungen")).font(.title2.bold())
                Spacer()
            }.padding(.horizontal, 22).padding(.vertical, 17)
            Divider()
            settingsForm
            Divider()
            HStack {
                Spacer()
                Button(String(localized: "Schließen")) { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }.padding(16)
        }
        .frame(width: 590, height: 568)
        .onExitCommand { dismiss() }
    }

    private var settingsForm: some View {
        Form {
            Section(String(localized: "Allgemein")) {
                Toggle(
                    String(localized: "DockOnce bei der Anmeldung öffnen"),
                    isOn: Binding(get: { model.login == .enabled }, set: model.setLogin)
                )
                .disabled(model.loginBusy || model.login == .requiresApproval)
                if let issue = model.loginIssue {
                    Text(issue).font(.caption).foregroundStyle(.secondary)
                }
                if model.login == .requiresApproval || model.loginIssue != nil {
                    Button(String(localized: "Anmeldeobjekte öffnen …")) {
                        SMAppService.openSystemSettingsLoginItems()
                    }
                }
                Toggle(String(localized: "Symbol in der Menüleiste zeigen"), isOn: $showSymbol).onChange(
                    of: showSymbol
                ) {
                    _, visible in visibilityChanged(visible)
                }
                if !showSymbol {
                    Text(
                        String(
                            localized:
                                "Öffne DockOnce über „Programme“ oder Spotlight. Über das Zahnrad kannst du das Symbol wieder einblenden."
                        )
                    ).font(.callout).foregroundStyle(.secondary)
                }
            }
            if let retained = model.config.retained, !retained.isEmpty {
                Section(String(localized: "Gespeicherte Konten ohne Freigabe")) {
                    ForEach(retained.keys.sorted { $0.uuidString < $1.uuidString }, id: \.self) { id in
                        HStack {
                            Text((model.users[id] ?? String(localized: "Konto")) + " · " + (retained[id] ?? ""))
                            Spacer()
                            Button(String(localized: "Löschen …")) { removeCredential = id }
                        }
                    }
                }
            }
            Section(String(localized: "Netzwerk")) {
                Toggle(
                    String(localized: "Automatik für alle Freigaben pausieren"),
                    isOn: Binding(get: { model.config.suspended }, set: model.suspend))
                Text(
                    String(localized: "Automatik nur in vertrauenswürdigen Netzwerken verwenden.")
                ).foregroundStyle(.secondary)
                if model.discovery.denied { NetworkAccessHelp() }
            }
            updates
        }.formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .onDisappear { model.discovery.endRecheck() }
            .onAppear {
                model.discovery.recheckIfDenied()
                model.login = SMAppService.mainApp.status
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) {
                _ in
                model.discovery.recheckIfDenied()
                model.login = SMAppService.mainApp.status
            }
            .alert(
                String(localized: "Gespeichertes Konto löschen?"),
                isPresented: Binding(
                    get: { removeCredential != nil }, set: { if !$0 { removeCredential = nil } }),
                presenting: removeCredential
            ) { id in
                Button(String(localized: "Löschen"), role: .destructive) { Task { await model.discard(id) } }
                Button(String(localized: "Abbrechen"), role: .cancel) {}
            }
    }
    var updates: some View {
        Section(String(localized: "Updates")) {
            LabeledContent(
                "DockOnce",
                value: String(localized: "Version ")
                    + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                        ?? "1.0"))
            if let updater = model.updater?.updater {
                Toggle(String(localized: "Automatisch nach Updates suchen"), isOn: $updateAuto).onChange(
                    of: updateAuto
                ) {
                    _, v in updater.automaticallyChecksForUpdates = v
                }
                Toggle(String(localized: "Updates automatisch installieren"), isOn: $updateInstall).disabled(
                    !updateAuto
                )
                .onChange(of: updateInstall) { _, v in updater.automaticallyDownloadsUpdates = v }
                LabeledContent(
                    String(localized: "Letzte Suche"),
                    value: updater.lastUpdateCheckDate?.formatted() ?? String(localized: "Noch nie"))
                Button(String(localized: "Nach Updates suchen …")) { model.updates() }.disabled(
                    !updater.canCheckForUpdates
                )
                .onAppear {
                    updateAuto = updater.automaticallyChecksForUpdates
                    updateInstall = updater.automaticallyDownloadsUpdates
                }
            } else {
                Label(String(localized: "Lokale Testversion"), systemImage: "hammer")
                Text(
                    String(localized: "Automatische Updates sind noch nicht verfügbar.")
                ).foregroundStyle(.secondary)
            }
        }
    }
}
struct NetworkAccessHelp: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "Erlaube DockOnce den Zugriff unter „Lokales Netzwerk“ (Local Network)."))
                .font(.callout).foregroundStyle(.secondary)
            Button(String(localized: "Datenschutz & Sicherheit öffnen …")) {
                NSWorkspace.shared.open(
                    URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension")!)
            }
        }
    }
}
