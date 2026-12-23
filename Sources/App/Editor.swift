import SwiftUI

private enum Login: Hashable {
    case guest, new
    case existing(UUID)
    case replace(UUID)
}
private enum Page { case browse, configure, shares }
private struct SheetHeight: NSViewRepresentable {
    let height: CGFloat
    let reduceMotion: Bool

    final class Coordinator {
        var requestedHeight: CGFloat?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        guard let window = view.window, window.sheetParent != nil,
            let content = window.contentView, context.coordinator.requestedHeight != height else { return }
        context.coordinator.requestedHeight = height
        let delta = height - content.bounds.height
        guard abs(delta) >= 0.5 else { return }
        var target = window.frame
        target.origin.y -= delta
        target.size.height += delta
        if reduceMotion {
            window.setFrame(target, display: true)
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.24
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                window.animator().setFrame(target, display: true)
            }
        }
    }
}

struct ServerIcon: View {
    let image: NSImage?
    var fallback = "server.rack"

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).renderingMode(.original).resizable().scaledToFit()
            } else {
                Image(systemName: fallback).font(.title2)
            }
        }
        .frame(width: 30, height: 30)
        .accessibilityHidden(true)
    }
}

struct ConnectionSwitches: View {
    @Binding var onStart: Bool
    @Binding var reconnect: Bool

    var body: some View {
        Group {
            Toggle(String(localized: "Bei App-Start verbinden"), isOn: $onStart)
            Toggle(String(localized: "Nach Abbruch erneut verbinden"), isOn: $reconnect)
        }
        .toggleStyle(.switch)
    }
}

struct Editor: View {
    let model: Coordinator
    let original: Share?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var discovery: Discovery { model.discovery }
    @State private var page = Page.browse
    @State private var address = ""
    @State private var search = ""
    @State private var selected: String?
    @State private var login = Login.new
    @State private var username = ""
    @State private var password = ""
    @State private var title = ""
    @State private var auto = true
    @State private var reconnect = true
    @State private var note = ""
    @State private var error = ""
    @State private var available = [Target]()
    @State private var chosen = Set<String>()
    @State private var initial = Set<String>()
    @State private var confirmRemoval = false
    private var picked: [Target] {
        available.filter { chosen.contains($0.key) && !initial.contains($0.key) }
    }
    private var removals: [Share] {
        guard original != nil && page == .shares else { return [] }
        return model.items.filter { initial.contains($0.target.key) && !chosen.contains($0.target.key) }
    }

    @State private var job: Task<Void, Never>?
    @State private var temporary: Volume?
    @State private var confirming = false
    @FocusState private var focus: Bool
    private var target: Target? { try? Target.parse(address) }
    private var server: String { target?.server ?? "" }
    private var accounts: [UUID] {
        var seen = Set<UUID>()
        let saved = (model.config.retained ?? [:]).filter { $0.value == server }.keys.sorted {
            $0.uuidString < $1.uuidString
        }
        return (model.items.filter { $0.target.server == server }.compactMap(\.account) + saved).filter {
            seen.insert($0).inserted
        }
    }
    private var selecting: Bool { target?.share.isEmpty == true }
    private var shouldList: Bool { selecting || (original == nil && temporary == nil) }
    private var devices: [Device] {
        discovery.devices.filter {
            search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)
                || ($0.server?.localizedCaseInsensitiveContains(search) ?? false)
        }
    }
    private var current: [Volume] {
        model.volumes.filter { search.isEmpty || $0.target.key.localizedCaseInsensitiveContains(search) }
    }

    private var busy: Bool { job != nil }
    private var canSubmit: Bool {
        guard target != nil, !busy else { return false }
        switch login {
        case .new, .replace: return !username.trimmingCharacters(in: .whitespaces).isEmpty && !password.isEmpty
        default: return true
        }
    }
    private var showsConnectionOptions: Bool {
        original == nil && available.contains { !initial.contains($0.key) }
    }

    private var sheetHeight: CGFloat {
        guard page == .shares else { return 568 }
        // Leave the native form scrollable for servers with many shares.
        let base: CGFloat = showsConnectionOptions ? 316 : 186
        return min(568, max(320, base + CGFloat(available.count) * 38))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Group {
                    if page == .shares && original == nil {
                        Text(String(localized: "Freigaben auf diesem Server"))
                    } else {
                        Text(
                            original == nil
                                ? String(localized: "Freigabe hinzufügen")
                                : String(localized: "Freigabe bearbeiten"))
                    }
                }.font(.title2.bold())
                Spacer()
                if busy { ProgressView().controlSize(.small) }
            }.padding(.horizontal, 22).padding(.vertical, 17)
            Divider()
            ZStack {
                switch page {
                case .browse: browse.transition(.opacity)
                case .configure: configuration.transition(.opacity)
                case .shares: shareList.transition(.opacity)
                }
            }
            .clipped()
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: page)
            if model.waitingToRelaunch {
                Text(String(localized: "Schließe diesen Dialog ab, damit DockOnce das Update installieren kann."))
                    .foregroundStyle(.secondary).padding(.horizontal).padding(.bottom, 8)
            }
            if !error.isEmpty {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).padding(
                    .horizontal
                ).padding(.bottom, 8)
            }
            if !note.isEmpty { Text(note).foregroundStyle(.secondary).padding(.horizontal).padding(.bottom, 8) }
            Divider()
            footer.padding(16)
        }
            .frame(width: 590)
            .frame(minHeight: 320, idealHeight: 568, maxHeight: 568)
            .background(SheetHeight(height: sheetHeight, reduceMotion: reduceMotion))
            .presentationSizing(.fitted)
            .interactiveDismissDisabled()
            .onAppear {
                if let original {
                    configure(original)
                    if !model.isBlocked(original) { listShares() }
                } else {
                    model.refresh()
                    discovery.start()
                }
            }.onDisappear {
                discovery.stop()
                password = ""
                job?.cancel()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) {
                _ in
                if page == .browse && original == nil && discovery.denied { discovery.start() }
            }
            .onChange(of: server) { old, new in
                if !old.isEmpty && old != new {
                    login = .new
                    username = ""
                    password = ""
                    available = []
                    chosen.removeAll()
                    note = ""
                }
            }
            .onChange(of: target?.key) { old, new in
                if old != nil && old != new {
                    note = ""
                }
            }
            .onChange(of: login) { _, v in
                password = ""
                note = ""
                error = ""
                if case .replace(let id) = v { username = model.users[id] ?? "" }
            }
            .alert(String(localized: "Auswahl aus DockOnce entfernen?"), isPresented: $confirmRemoval) {
                Button(String(localized: "Entfernen und speichern"), role: .destructive) { save() }
                Button(String(localized: "Abbrechen"), role: .cancel) {}
            } message: {
                Text(
                    removals.map { $0.target.share }.joined(separator: ", ") + "\n"
                        + String(
                            localized:
                                "Dateien, bestehende Verbindungen und gespeicherte Konten bleiben erhalten."))
            }
            .alert(String(localized: "Mit diesem Server verbinden?"), isPresented: $confirming) {
                Button(String(localized: "Verbinden")) { test() }
                Button(String(localized: "Abbrechen"), role: .cancel) {}
            } message: {
                Text(
                    String(
                        localized:
                            "\(server)\nNur in einem vertrauenswürdigen Netzwerk bestätigen. Die Freigabe wird zum Testen verbunden."
                    )
                )
            }
    }
    var browse: some View {
        VStack(spacing: 8) {
            TextField(String(localized: "Geräte und Freigaben suchen"), text: $search).textFieldStyle(
                .roundedBorder
            ).padding(
                .horizontal, 18
            ).padding(.top, 12)
            List(selection: $selected) {
                if !current.isEmpty {
                    Section(String(localized: "Bereits verbunden")) {
                        ForEach(current) { v in
                            HStack {
                                Image(systemName: "externaldrive.connected.to.line.below").font(.title2)
                                VStack(alignment: .leading) {
                                    Text(v.target.share)
                                    Text(v.target.host).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if model.items.contains(where: { $0.target.key == v.target.key }) {
                                    Text(String(localized: "Eingerichtet")).foregroundStyle(.secondary)
                                }
                            }.contentShape(Rectangle()).tag(v.id)
                        }
                    }
                }
                Section(String(localized: "Im Netzwerk")) {
                    ForEach(devices) { d in
                        HStack {
                            ServerIcon(image: d.icon)
                            VStack(alignment: .leading) {
                                Text(d.name)
                                Text(d.server ?? String(localized: "Adresse wird aufgelöst …")).font(.caption)
                                    .foregroundStyle(
                                        .secondary)
                            }
                            Spacer()
                        }.contentShape(Rectangle()).tag(d.id)
                    }
                    if discovery.denied {
                        NetworkAccessHelp()
                    } else if devices.isEmpty {
                        if discovery.searching {
                            HStack {
                                ProgressView().controlSize(.small)
                                Text(String(localized: "Dateiserver werden gesucht …"))
                            }
                        } else {
                            Text(
                                String(
                                    localized:
                                        "Keine passenden Server gefunden. Geräte ohne Bonjour kannst du über ihre Adresse hinzufügen."
                                )
                            ).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            // Let the list select on mouse-down without waiting for a second click.
            .contextMenu(forSelectionType: String.self) { _ in
                EmptyView()
            } primaryAction: { ids in
                if let id = ids.first { choose(id) }
            }
            HStack {
                Spacer()
                Button {
                    discovery.start()
                    model.refresh()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }.help(String(localized: "Erneut suchen"))
            }.padding(.horizontal, 18).padding(.bottom, 10)
        }
    }
    var configuration: some View {
        Form {
            Section {
                TextField(String(localized: "Adresse"), text: $address, prompt: Text("smb://nas.local/Team"))
                    .focused($focus)
                    .disabled(busy || temporary != nil).autocorrectionDisabled()
                if !address.isEmpty && target == nil {
                    Text(Issue.address.message).font(.caption).foregroundStyle(.secondary)
                }
                if let target, !target.share.isEmpty {
                    TextField(String(localized: "Name"), text: $title, prompt: Text(target.share))
                }
            }
            Section {
                if let old = original?.account, login != .existing(old), login != .replace(old) {
                    Text(
                        String(localized: "Beim Kontowechsel werden nicht mehr verwendete Zugangsdaten entfernt.")
                    ).font(.caption)
                }
                Picker(String(localized: "Konto"), selection: $login) {
                    ForEach(accounts, id: \.self) { id in
                        Text(model.users[id] ?? String(localized: "Gespeichertes Konto")).tag(Login.existing(id))
                    }
                    if let id = original?.account, original?.target.server == server {
                        Text(String(localized: "Zugangsdaten ändern …")).tag(Login.replace(id))
                    }
                    Text(String(localized: "Neues Konto …")).tag(Login.new)
                    Text(String(localized: "Gast")).tag(Login.guest)
                }
                switch login {
                case .new, .replace:
                    TextField(
                        String(localized: "Benutzername"), text: $username,
                        prompt: Text(String(localized: "Benutzer oder DOMÄNE\\Benutzer")))
                    SecureField(String(localized: "Passwort"), text: $password)
                    if case .replace = login {
                        Text(String(localized: "Ändert die Anmeldung für alle Freigaben dieses Kontos.")).font(
                            .caption)
                    }
                    Text(
                        String(
                            localized: "DockOnce speichert deine Zugangsdaten sicher im Schlüsselbund dieses Mac."
                        )
                    ).font(
                        .caption
                    ).foregroundStyle(.secondary)
                default: EmptyView()
                }
            }
            if !selecting && original == nil {
                connectionSection
            }
        }.formStyle(.grouped).disabled(busy)
    }
    private var connectionSection: some View {
        Section(String(localized: "Automatik")) {
            ConnectionSwitches(onStart: $auto, reconnect: $reconnect)
        }
    }

    var shareList: some View {
        Form {
            Section {
                ForEach(available, id: \.key) { item in
                    let existing = model.items.first { $0.target.key == item.key }
                    Toggle(
                        isOn: Binding(
                            get: { chosen.contains(item.key) },
                            set: { enabled in
                                if enabled { chosen.insert(item.key) } else { chosen.remove(item.key) }
                            }
                        )
                    ) {
                        HStack {
                            Label(item.share, systemImage: "folder.fill").lineLimit(1)
                            Spacer()
                            if let existing {
                                Text(
                                    model.mounted(existing) != nil
                                        ? String(localized: "Verbunden") : String(localized: "Eingerichtet")
                                )
                                .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }.toggleStyle(.checkbox)
                        .disabled(existing != nil && original == nil)
                }
            } header: {
                HStack(spacing: 8) {
                    ServerIcon(image: model.icons.image(for: server))
                    Text(server).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
                .task(id: server) { await model.icons.lookup([server]) }
            }
            if showsConnectionOptions {
                connectionSection
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .disabled(busy)
    }

    func listShares() {
        guard let requested = target, let t = try? Target.parse(requested.server) else { return }
        error = ""
        note = ""
        job = Task {
            defer { job = nil }
            do {
                try model.reserve(t.server)
                defer { model.release(t.server) }
                let info = try await credentials()
                try Task.checkCancellation()
                let result = try await ShareListing().list(t, secret: info)
                try Task.checkCancellation()
                guard !result.isEmpty else {
                    error = String(
                        localized: "Keine sichtbaren Freigaben. Du kannst einen vollständigen SMB-Pfad eingeben.")
                    return
                }
                available = result
                // Previously configured shares may be hidden from this account.
                // Keep those untouched unless the user explicitly deselects them.
                let visible = Set(result.map(\.key))
                let saved = model.items.map(\.target).filter {
                    $0.server == t.server && !visible.contains($0.key)
                }
                available.append(contentsOf: saved)
                if !requested.share.isEmpty && !available.contains(where: { $0.key == requested.key }) {
                    available.insert(requested, at: 0)
                }
                let keys = Set(available.map(\.key))
                initial = Set(model.items.map(\.target.key)).intersection(keys)
                chosen = initial
                if !requested.share.isEmpty { chosen.insert(requested.key) }
                page = .shares
            } catch {
                if !Task.isCancelled {
                    self.error =
                        String(localized: "Freigaben konnten nicht geladen werden. ") + error.localizedDescription
                }
            }
        }
    }

    var footer: some View {
        HStack {
            if page == .shares {
                Button(original == nil ? String(localized: "Zurück") : String(localized: "Adresse und Konto …")) {
                    page = .configure
                    error = ""
                    chosen.removeAll()
                }.disabled(busy)
                Text(String(localized: "\(chosen.count) ausgewählt")).foregroundStyle(.secondary)
            } else if page == .browse {
                Button(String(localized: "Adresse eingeben …")) { manual("") }
            } else {
                if original == nil && temporary == nil {
                    Button(String(localized: "Zurück")) {
                        page = .browse
                        available = []
                        chosen.removeAll()
                        address = ""
                        password = ""
                        note = ""
                        error = ""
                        discovery.start()
                    }.disabled(busy)
                }
                if !selecting && original == nil && !error.isEmpty && temporary == nil {
                    Button(String(localized: "Nur diese Freigabe hinzufügen")) { save() }.disabled(!canSubmit)
                } else if !selecting {
                    Button(String(localized: "Verbindung testen")) { confirming = true }.disabled(!canSubmit)
                }
            }
            Spacer()
            Button(String(localized: "Abbrechen")) { cancel() }.keyboardShortcut(.cancelAction).disabled(
                model.isSaving)
            if page == .shares {
                Button(
                    original == nil
                        ? String(localized: "Hinzufügen und verbinden") : String(localized: "Speichern")
                ) {
                    if removals.isEmpty { save() } else { confirmRemoval = true }
                }
                .keyboardShortcut(.defaultAction).disabled(chosen == initial || busy)
            } else if page == .browse {
                Button(String(localized: "Weiter")) { if let selected { choose(selected) } }.keyboardShortcut(
                    .defaultAction
                )
                .disabled(selected == nil)
            } else {
                Button(
                    shouldList
                        ? String(localized: "Freigaben auswählen …")
                        : (original == nil ? String(localized: "Hinzufügen") : String(localized: "Speichern"))
                ) {
                    if shouldList {
                        listShares()
                    } else {
                        save()
                    }
                }.keyboardShortcut(.defaultAction).disabled(!canSubmit)
            }
        }
    }
    func manual(_ raw: String) {
        if let server = try? Target.parse(raw).server,
            let device = discovery.devices.first(where: { $0.server == server }) {
            model.icons.remember(device)
        }
        address = raw
        page = .configure
        discovery.stop()
        error = ""
        if raw.isEmpty { focus = true }
        if accounts.count == 1, let id = accounts.first { login = .existing(id) }
    }
    func choose(_ id: String) {
        if let v = current.first(where: { $0.id == id }) {
            if let s = model.items.first(where: { $0.target.key == v.target.key }) {
                model.selection = s.id
                dismiss()
                return
            }
            manual(v.target.url.absoluteString)
        } else if let server = devices.first(where: { $0.id == id })?.server {
            manual(server)
        } else {
            error = String(
                localized: "Der Server ist noch nicht aufgelöst. Bitte erneut suchen oder die Adresse eingeben.")
        }
    }
    func configure(_ s: Share) {
        page = .configure
        address = s.target.url.absoluteString
        title = s.name
        auto = s.onStart
        reconnect = s.reconnect
        if let id = s.account {
            login = model.isBlocked(s) ? .replace(id) : .existing(id)
        } else {
            login = .guest
        }
    }
    func credentials() async throws -> Secret? {
        switch login {
        case .guest: return nil
        case .existing(let id):
            guard !model.config.blocked.contains(id) else { throw Issue.auth }
            return try await model.vault.read(id, server: server)
        default:
            return Secret(server: server, user: username.trimmingCharacters(in: .whitespaces), password: password)
        }
    }
    func test() {
        guard let t = target else { return }
        error = ""
        note = ""
        job = Task {
            defer { job = nil }
            do {
                try model.reserve(t.server)
                defer { model.release(t.server) }
                let info = try await credentials()
                let before = await model.scan()
                if before.contains(where: { $0.target.key == t.key }) {
                    model.refresh()
                    note = String(
                        localized: "Bereits verbunden. Das Passwort konnte nicht gesondert geprüft werden.")
                    return
                }
                let paths = try await model.routes.mount(t, secret: info)
                try Task.checkCancellation()
                let after = await model.scan()
                let matches = after.filter {
                    paths.contains($0.path) && $0.target.server == t.server
                        && t.key == $0.target.key
                }
                model.refresh()
                guard !matches.isEmpty else { throw Issue.conflict }
                if matches.count == 1, !before.contains(matches[0]) { temporary = matches[0] }
                note = String(localized: "Verbindung hergestellt.")
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
    func save() {
        error = ""
        note = ""
        job = Task {
            defer { job = nil }
            do {
                let parsed = try Target.parse(address)
                let targets = page == .shares ? picked : [parsed]
                let removedIDs = Set(removals.map(\.id))
                guard !targets.isEmpty || !removedIDs.isEmpty,
                    targets.allSatisfy({ !$0.share.isEmpty && $0.server == server })
                else {
                    throw Issue.address
                }
                if targets.isEmpty {
                    try await model.save([], credential: nil, replace: nil, removing: removedIDs)
                    dismiss()
                    return
                }
                var account: UUID?
                var replace: UUID?
                var new: Secret?
                switch login {
                case .existing(let id):
                    account = id
                    _ = try await credentials()
                case .replace(let id):
                    replace = id
                    new = try await credentials()
                case .new: new = try await credentials()
                case .guest: break
                }
                if new != nil,
                    let match = accounts.first(where: { model.users[$0]?.lowercased() == new?.user.lowercased() }
                    ),
                    match != replace
                {
                    throw Issue.duplicateUser
                }
                let changes = targets.map { t in
                    var s = Share(
                        target: t,
                        name: t.key == parsed.key ? title.trimmingCharacters(in: .whitespacesAndNewlines) : "",
                        account: account,
                        onStart: auto, reconnect: reconnect)
                    if let original, page != .shares { s.id = original.id }
                    return s
                }
                try Task.checkCancellation()
                try await model.save(
                    changes, credential: new, replace: replace, connectNow: page == .shares || original == nil,
                    removing: removedIDs)
                temporary = nil
                password = ""
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
    func cancel() {
        job?.cancel()
        password = ""
        if let temporary {
            Task {
                try? await Volumes.unmount(temporary)
                model.refresh()
            }
        }
        dismiss()
    }
}
