import SwiftUI

private enum Login: Hashable {
    case guest, new
    case existing(UUID)
    case replace(UUID)
}
private enum Page { case browse, configure, shares }
struct Editor: View {
    let model: Coordinator
    let original: Share?
    @Environment(\.dismiss) private var dismiss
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
    @State private var folders: [String] = []
    @State private var preferred = ""
    @State private var note = ""
    @State private var error = ""
    @State private var available = [Target]()
    @State private var chosen = Set<String>()
    private var picked: [Target] { available.filter { chosen.contains($0.key) } }

    @State private var job: Task<Void, Never>?
    @State private var temporary: Volume?
    @State private var confirming = false
    @FocusState private var focus: Bool
    private var target: Target? { (try? Target.parse(address))?.target }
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
    private var devices: [Device] {
        discovery.devices.filter {
            search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)
                || ($0.server?.localizedCaseInsensitiveContains(search) ?? false)
        }
    }
    private var current: [Volume] {
        model.volumes.filter { search.isEmpty || $0.target.key.localizedCaseInsensitiveContains(search) }
    }
    private var volume: Volume? { model.volumes.first { $0.target.key == target?.key } }
    private var busy: Bool { job != nil }
    private var canSubmit: Bool {
        guard target != nil, !busy else { return false }
        switch login {
        case .new, .replace: return !username.trimmingCharacters(in: .whitespaces).isEmpty && !password.isEmpty
        default: return true
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(original == nil ? "Freigabe hinzufügen" : "Freigabe bearbeiten").font(.title2.bold())
                Spacer()
                if busy { ProgressView().controlSize(.small) }
            }.padding(.horizontal, 22).padding(.vertical, 17)
            Divider()
            switch page {
            case .browse: browse
            case .configure: configuration
            case .shares: shareList
            }
            if !error.isEmpty {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).padding(
                    .horizontal
                ).padding(.bottom, 8)
            }
            if !note.isEmpty { Text(note).foregroundStyle(.secondary).padding(.horizontal).padding(.bottom, 8) }
            Divider()
            footer.padding(16)
        }.frame(width: 590, height: 568)
            .interactiveDismissDisabled()
            .onAppear {
                if let original {
                    configure(original)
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
                    folders = []
                    preferred = ""
                }
            }
            .onChange(of: login) { _, v in
                password = ""
                note = ""
                error = ""
                if case .replace(let id) = v { username = model.users[id] ?? "" }
            }
            .alert("Mit diesem Server verbinden?", isPresented: $confirming) {
                Button("Verbinden") { test() }
                Button("Abbrechen", role: .cancel) {}
            } message: {
                Text(
                    "\(server)\nNur in einem vertrauenswürdigen Netzwerk bestätigen. Die Freigabe wird zum Testen verbunden."
                )
            }
    }
    var browse: some View {
        VStack(spacing: 8) {
            TextField("Geräte und Freigaben suchen", text: $search).textFieldStyle(.roundedBorder).padding(
                .horizontal, 18
            ).padding(.top, 12)
            List(selection: $selected) {
                if !current.isEmpty {
                    Section("Bereits verbunden") {
                        ForEach(current) { v in
                            HStack {
                                Image(systemName: "externaldrive.connected.to.line.below").font(.title2)
                                VStack(alignment: .leading) {
                                    Text(v.target.share)
                                    Text(v.target.host).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if model.items.contains(where: { $0.target.key == v.target.key }) {
                                    Text("Eingerichtet").foregroundStyle(.secondary)
                                }
                            }.contentShape(Rectangle()).tag(v.id).onTapGesture(count: 2) { choose(v.id) }
                        }
                    }
                }
                Section("Im Netzwerk") {
                    ForEach(devices) { d in
                        HStack {
                            if let image = d.icon {
                                Image(nsImage: image).resizable().scaledToFit().frame(width: 30, height: 30)
                            } else {
                                Image(systemName: "server.rack").font(.title2).frame(width: 30)
                            }
                            VStack(alignment: .leading) {
                                Text(d.name)
                                Text(d.server ?? "Adresse wird aufgelöst …").font(.caption).foregroundStyle(
                                    .secondary)
                            }
                            Spacer()
                        }.contentShape(Rectangle()).tag(d.id).onTapGesture(count: 2) { choose(d.id) }
                    }
                    if discovery.denied {
                        NetworkAccessHelp()
                    } else if devices.isEmpty {
                        if discovery.searching {
                            HStack {
                                ProgressView().controlSize(.small)
                                Text("Dateiserver werden gesucht …")
                            }
                        } else {
                            Text(
                                "Keine passenden Server gefunden. Geräte ohne Bonjour kannst du über ihre Adresse hinzufügen."
                            ).foregroundStyle(.secondary)
                        }
                    }
                }
            }.listStyle(.inset)
            HStack {
                Spacer()
                Button {
                    discovery.start()
                    model.refresh()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }.help("Erneut suchen")
            }.padding(.horizontal, 18).padding(.bottom, 10)
        }
    }
    var configuration: some View {
        Form {
            Section {
                TextField("Adresse", text: $address, prompt: Text("smb://nas.local/Team")).focused($focus)
                    .disabled(busy || temporary != nil).autocorrectionDisabled()
                if !address.isEmpty && target == nil {
                    Text(Issue.address.message).font(.caption).foregroundStyle(.secondary)
                }
                if let target, !target.share.isEmpty {
                    TextField("Name", text: $title, prompt: Text(target.share))
                    if let folder = (try? Target.parse(address))?.folder, !folder.isEmpty {
                        LabeledContent("Unterordner", value: folder)
                    }
                }
            }
            Section {
                if let old = original?.account, login != .existing(old), login != .replace(old) {
                    Text("Beim Kontowechsel werden nicht mehr verwendete Zugangsdaten entfernt.").font(.caption)
                }
                Picker("Konto", selection: $login) {
                    ForEach(accounts, id: \.self) { id in
                        Text(model.users[id] ?? "Gespeichertes Konto").tag(Login.existing(id))
                    }
                    if let id = original?.account, original?.target.server == server {
                        Text("Zugangsdaten ändern …").tag(Login.replace(id))
                    }
                    Text("Neues Konto …").tag(Login.new)
                    Text("Gast").tag(Login.guest)
                }
                switch login {
                case .new, .replace:
                    TextField("Benutzername", text: $username, prompt: Text("Benutzer oder DOMÄNE\\Benutzer"))
                    SecureField("Passwort", text: $password)
                    if case .replace = login {
                        Text("Ändert die Anmeldung für alle Freigaben dieses Kontos.").font(.caption)
                    }
                    Text("DockOnce speichert deine Zugangsdaten sicher im Schlüsselbund dieses Mac.").font(
                        .caption
                    ).foregroundStyle(.secondary)
                default: EmptyView()
                }
            }
            if !selecting {
                Section {
                    Toggle("Bei App-Start verbinden", isOn: $auto)
                    Toggle("Nach Abbruch erneut verbinden", isOn: $reconnect)
                }
                Section("Schnellzugriffe") {
                    ForEach(folders, id: \.self) { folder in
                        HStack {
                            Label(folder, systemImage: "folder")
                            Spacer()
                            Button {
                                folders.removeAll { $0 == folder }
                                if preferred == folder { preferred = "" }
                            } label: {
                                Image(systemName: "minus.circle")
                            }.buttonStyle(.borderless)
                        }
                    }
                    if !folders.isEmpty {
                        Picker("Standardordner", selection: $preferred) {
                            Text("Freigabe").tag("")
                            ForEach(folders, id: \.self) { Text($0).tag($0) }
                        }
                    }
                    Button("Unterordner auswählen …") { selectFolder() }.disabled(volume == nil)
                        .help(volume == nil ? "Zuerst die Verbindung testen" : "Unterordner auswählen")
                }
            }
        }.formStyle(.grouped).disabled(busy)
    }
    var shareList: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(target?.host ?? server, systemImage: "server.rack").font(.headline).padding(.horizontal, 20)
            List(available, id: \.key) { item in
                let existing = model.items.contains { $0.target.key == item.key && $0.id != original?.id }
                Toggle(
                    isOn: Binding(
                        get: { existing || chosen.contains(item.key) },
                        set: { enabled in
                            if enabled {
                                if original != nil { chosen.removeAll() }
                                chosen.insert(item.key)
                            } else {
                                chosen.remove(item.key)
                            }
                        })
                ) {
                    HStack {
                        Label(item.share, systemImage: "folder.fill").lineLimit(1)
                        Spacer()
                        if existing { Text("Eingerichtet").foregroundStyle(.secondary).font(.caption) }
                    }
                }.toggleStyle(.checkbox).disabled(existing).padding(.vertical, 4)
            }.listStyle(.inset)
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Bei App-Start verbinden", isOn: $auto)
                Toggle("Nach Abbruch erneut verbinden", isOn: $reconnect)
            }.padding(.horizontal, 20)
        }.padding(.vertical, 14).disabled(busy)
    }

    func listShares() {
        guard let t = target, t.share.isEmpty else { return }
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
                    error = "Keine sichtbaren Freigaben. Du kannst einen vollständigen SMB-Pfad eingeben."
                    return
                }
                available = result
                chosen.removeAll()
                page = .shares
            } catch {
                if !Task.isCancelled {
                    self.error = "Freigaben konnten nicht geladen werden. " + error.localizedDescription
                }
            }
        }
    }

    var footer: some View {
        HStack {
            if page == .shares {
                Button("Zurück") {
                    page = .configure
                    error = ""
                    chosen.removeAll()
                }.disabled(busy)
                Text("\(chosen.count) ausgewählt").foregroundStyle(.secondary)
            } else if page == .browse {
                Button("Adresse eingeben …") { manual("") }
            } else {
                if original == nil && temporary == nil {
                    Button("Zurück") {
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
                if !selecting {
                    Button("Verbindung testen") { confirming = true }.disabled(!canSubmit)
                }
            }
            Spacer()
            Button("Abbrechen") { cancel() }.keyboardShortcut(.cancelAction).disabled(model.isSaving)
            if page == .shares {
                Button(original == nil ? "Hinzufügen" : "Speichern") { save() }
                    .keyboardShortcut(.defaultAction).disabled(chosen.isEmpty || busy)
            } else if page == .browse {
                Button("Weiter") { if let selected { choose(selected) } }.keyboardShortcut(.defaultAction)
                    .disabled(selected == nil)
            } else {
                Button(selecting ? "Freigaben auswählen …" : (original == nil ? "Hinzufügen" : "Speichern")) {
                    if selecting { listShares() } else { save() }
                }.keyboardShortcut(.defaultAction).disabled(!canSubmit)
            }
        }
    }
    func manual(_ raw: String) {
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
            error = "Der Server ist noch nicht aufgelöst. Bitte erneut suchen oder die Adresse eingeben."
        }
    }
    func configure(_ s: Share) {
        page = .configure
        address = s.target.url.absoluteString
        title = s.name
        auto = s.onStart
        reconnect = s.reconnect
        folders = s.folders
        preferred = s.preferred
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
                let before = await Task.detached { Volumes.snapshot() }.value
                if before.contains(where: { $0.target.key == t.key }) {
                    model.refresh()
                    note = "Bereits verbunden. Das Passwort konnte nicht gesondert geprüft werden."
                    return
                }
                let paths = try await Mount().run(t, secret: info)
                try Task.checkCancellation()
                let after = await Task.detached { Volumes.snapshot() }.value
                let matches = after.filter {
                    paths.contains($0.path) && $0.target.server == t.server
                        && t.key == $0.target.key
                }
                model.refresh()
                guard !matches.isEmpty else { throw Issue.conflict }
                if matches.count == 1, !before.contains(matches[0]) { temporary = matches[0] }
                note = "Verbindung hergestellt. Du kannst jetzt einen Unterordner wählen."
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
    func selectFolder() {
        guard let volume else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.directoryURL = volume.url
        panel.prompt = "Auswählen"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                let prefix = volume.path + "/"
                guard url.path.hasPrefix(prefix) else {
                    error = Issue.folder.message
                    return
                }
                let path = String(url.path.dropFirst(prefix.count))
                guard (try? await Volumes.contained(volume.url, folder: path)) != nil else {
                    error = Issue.folder.message
                    return
                }
                if !folders.contains(path) { folders.append(path) }
                preferred = path
            }
        }
    }
    func save() {
        error = ""
        note = ""
        job = Task {
            defer { job = nil }
            do {
                let parsed = try Target.parse(address)
                let targets = page == .shares ? picked : [parsed.target]
                guard !targets.isEmpty, original == nil || targets.count == 1,
                    targets.allSatisfy({ !$0.share.isEmpty && $0.server == server })
                else {
                    throw Issue.address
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
                        name: targets.count > 1 ? "" : title.trimmingCharacters(in: .whitespacesAndNewlines),
                        account: account,
                        onStart: auto, reconnect: reconnect)
                    if let original { s.id = original.id }
                    if page != .shares || original?.target.key == t.key {
                        s.folders = folders
                        s.preferred = preferred
                    }
                    if !parsed.folder.isEmpty {
                        if !s.folders.contains(parsed.folder) { s.folders.append(parsed.folder) }
                        s.preferred = parsed.folder
                    }
                    return s
                }
                try Task.checkCancellation()
                try await model.save(changes, credential: new, replace: replace, connectNow: page == .shares)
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
