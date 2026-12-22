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

extension Lifecycle: NSMenuDelegate {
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
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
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
                for path in s.folders { sub.action(path) { model.open(s, folder: path) } }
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

private struct SettingsGear: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "gearshape").font(.system(size: 16, weight: .medium))
                .frame(width: 26, height: 26).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .modifier(GearSurface())
        .accessibilityLabel(String(localized: "Einstellungen")).help(String(localized: "Einstellungen (⌘,)"))
        .padding(2)
    }
}
private struct GearSurface: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.glassEffect(.regular.interactive(), in: Circle())
        } else {
            content.background(.regularMaterial, in: Circle()).overlay(
                Circle().strokeBorder(.secondary.opacity(0.25)))
        }
    }
}

@MainActor final class Lifecycle: NSObject, NSApplicationDelegate, NSToolbarDelegate, NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        guard let win = notification.object as? NSWindow else { return }
        if win === panel { panel = nil }
        if win === settingsPanel {
            model.discovery.endRecheck()
            settingsPanel = nil
        }
    }

    private var statusItem: NSStatusItem?
    private var settingsPanel: NSWindow?
    private let settingsID = NSToolbarItem.Identifier("DockOnce.settings")
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, settingsID]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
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
        item.isBordered = false
        item.view = NSHostingView(rootView: SettingsGear { [weak self] in self?.openPreferences() })
        item.target = self
        item.action = #selector(openPreferences)
        return item
    }
    @objc private func openPreferences() {
        installWindowCommands()
        if settingsPanel == nil {
            let win = NSWindow(
                contentViewController: NSHostingController(
                    rootView: AppSettings(
                        model: model, visibilityChanged: { [weak self] in self?.setSymbolVisible($0) })))
            win.styleMask = [.titled, .closable]
            win.isReleasedWhenClosed = false
            win.delegate = self
            win.title = String(localized: "Einstellungen")
            win.center()
            settingsPanel = win
        }
        model.login = SMAppService.mainApp.status
        NSApp.activate()
        model.discovery.recheckIfDenied()
        settingsPanel?.makeKeyAndOrderFront(nil)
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
    func show() {
        installWindowCommands()
        if panel == nil {
            let win = NSWindow(contentViewController: NSHostingController(rootView: SharesView(model: model)))
            win.styleMask = [.titled, .closable, .fullSizeContentView]
            win.isReleasedWhenClosed = false
            win.delegate = self
            win.title = "DockOnce"
            let bar = NSToolbar(identifier: "DockOnce.shares")
            bar.delegate = self
            bar.displayMode = .iconOnly
            win.toolbarStyle = .unifiedCompact
            win.toolbar = bar
            win.setFrameAutosaveName("DockOncePreferences")
            win.center()
            panel = win
        }
        model.login = SMAppService.mainApp.status
        NSApp.activate()
        panel?.makeKeyAndOrderFront(nil)
        model.refresh()
    }
    #if DEBUG
        func selfCheck() async {
            let menu = NSMenu()
            menu.autoenablesItems = false
            menuNeedsUpdate(menu)
            let count = menu.numberOfItems
            menuNeedsUpdate(menu)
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
            setSymbolVisible(false)
            guard statusItem == nil else { exit(1) }
            _ = applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
            guard panel?.isVisible == true,
                panel?.toolbar?.items.contains(where: { $0.itemIdentifier == settingsID }) == true
            else { exit(1) }
            openPreferences()
            guard settingsPanel?.isVisible == true, statusItem == nil else { exit(1) }
            settingsPanel?.close()
            panel?.close()
            guard settingsPanel == nil, panel == nil else { exit(1) }
            print("PASS hidden status item, reopen, gear, preferences and window release")
            let id = UUID()
            let probe = DOShares()
            let status = probe.read(
                server: "127.0.0.1:65534", share: "", path: "", username: nil, domain: nil, password: nil)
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
                let loopback = try Target.parse("smb://127.0.0.1:65534/DockOnce-Test").target
                do {
                    _ = try await Mount().run(loopback, secret: nil)
                    throw Issue.configuration
                } catch let failure as Issue {
                    print("Local negative NetFS probe:", failure)
                    if failure == .configuration { throw failure }
                }
                print("PASS Keychain insert/read/host binding/delete, D2 resource")
                exit(0)
            } catch {
                try? await model.vault.remove(id)
                print("FAIL \(error.localizedDescription)")
                exit(1)
            }
        }
    #endif
}
struct SharesView: View {
    @Bindable var model: Coordinator
    @State private var remove: Share?
    var selected: Share? { model.selection.flatMap { model.lookup($0) } }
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
        }.frame(width: 740, height: 505)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) {
                _ in
                model.login = SMAppService.mainApp.status
            }
            .sheet(item: $model.editor) { item in Editor(model: model, original: item.share) }
            .alert(
                String(localized: "Freigabe entfernen?"),
                isPresented: Binding(get: { remove != nil }, set: { if !$0 { remove = nil } }), presenting: remove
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
        } else {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    List(model.items, selection: $model.selection) { s in
                        HStack {
                            Image(systemName: model.statusIcon(s)).foregroundStyle(
                                model.stage(s) == .online ? Color.green : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.label).fontWeight(.medium)
                                Text(s.target.host).font(.caption).foregroundStyle(.secondary)
                            }.lineLimit(1)
                        }.padding(.vertical, 4).tag(s.id)
                    }.listStyle(.sidebar)
                    Divider()
                    HStack {
                        Button {
                            model.edit()
                        } label: {
                            Image(systemName: "plus")
                        }.help(String(localized: "Freigabe hinzufügen"))
                        Button {
                            remove = selected
                        } label: {
                            Image(systemName: "minus")
                        }.help(String(localized: "Freigabe entfernen")).disabled(selected == nil)
                        Spacer()
                        Button {
                            model.refresh(resume: true)
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }.help(String(localized: "Status prüfen"))
                    }.buttonStyle(.borderless).padding(12)
                }.frame(width: 218)
                Divider()
                if let s = selected {
                    details(s)
                } else {
                    ContentUnavailableView(String(localized: "Freigabe auswählen"), systemImage: "folder")
                }
            }
        }
    }
    func details(_ s: Share) -> some View {
        Form {
            Section {
                HStack {
                    Label(s.label, systemImage: "externaldrive.connected.to.line.below").font(.headline)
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
                        if !s.preferred.isEmpty {
                            Button(String(localized: "Freigabe öffnen")) { model.open(s, folder: "") }
                        }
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
            if !s.folders.isEmpty {
                Section(String(localized: "Unterordner")) {
                    ForEach(s.folders, id: \.self) { folder in
                        Button {
                            model.open(s, folder: folder)
                        } label: {
                            Label(folder, systemImage: "folder")
                        }.disabled(model.mounted(s) == nil)
                    }
                }
            }
            Section(String(localized: "Automatik")) {
                LabeledContent(
                    String(localized: "Bei App-Start verbinden"),
                    value: s.onStart ? String(localized: "Ein") : String(localized: "Aus"))
                LabeledContent(
                    String(localized: "Nach Abbruch verbinden"),
                    value: s.reconnect ? String(localized: "Ein") : String(localized: "Aus"))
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
    var body: some View {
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
            .frame(width: 540, height: 490)
            .onDisappear { model.discovery.endRecheck() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { event in
                if (event.object as? NSWindow)?.title == String(localized: "Einstellungen") {
                    model.discovery.recheckIfDenied()
                }
            }
            .onAppear {
                NSApp.activate()
                model.login = SMAppService.mainApp.status
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) {
                _ in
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
