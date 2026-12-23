import AppKit
import Network
import Security
import ServiceManagement
import Sparkle
import SwiftUI

enum Stage: Equatable {
    case idle, waiting, queued, connecting, online, uncertain, disconnecting
    case failed(Issue)
    var label: String {
        switch self {
        case .idle: String(localized: "Getrennt")
        case .waiting: String(localized: "Wartet auf Netz")
        case .queued: String(localized: "Vorgemerkt")
        case .connecting: String(localized: "Verbindet …")
        case .online: String(localized: "Verbunden")
        case .uncertain: String(localized: "Verbindung unklar")
        case .disconnecting: String(localized: "Trennt …")
        case .failed(let issue):
            issue == .auth || issue == .account ? String(localized: "Anmeldung nötig") : issue.message
        }
    }
}
@MainActor private final class UpdateEvents: NSObject, SPUUpdaterDelegate {
    func updater(
        _ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
        untilInvokingBlock installHandler: @escaping () -> Void
    ) -> Bool {
        Coordinator.shared.deferRelaunchIfNeeded(installHandler)
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        Coordinator.shared.cancelDeferredRelaunch()
    }
}
struct EditorID: Identifiable {
    let id = UUID()
    var share: Share?
}
@MainActor @Observable final class Coordinator {
    static let shared = Coordinator()
    let vault = Vault()
    private let store: Store
    let routes = BonjourRoutes()
    private let mountVolume: @MainActor (Target, Secret?) async throws -> [String]
    private let snapshot: @Sendable () -> [Volume]
    init(
        store: Store = Store(), snapshot: @escaping @Sendable () -> [Volume] = Volumes.snapshot,
        mountVolume: (@MainActor (Target, Secret?) async throws -> [String])? = nil
    ) {
        self.store = store
        self.snapshot = snapshot
        self.mountVolume = mountVolume ?? { [routes] in try await routes.mount($0, secret: $1) }
    }
    func scan() async -> [Volume] {
        let read = snapshot
        return await routes.normalize(Task.detached { read() }.value)
    }
    var config = Config()
    var volumes = [Volume]()
    var state = [UUID: Stage]()
    var next = [UUID: Date]()
    var users = [UUID: String]()
    var problem: String?
    var readOnly = false
    var online = false
    private var selectedID: UUID?
    var selectedShare: Share? { selectedID.flatMap(lookup) }
    var selection: UUID? {
        get { selectedShare?.id }
        set {
            if let newValue, lookup(newValue) == nil { return }
            selectedID = newValue
        }
    }
    @ObservationIgnored var alerts: ConnectionAlerts?
    var pendingRemoval: Share?
    var showingSettings = false
    var editor: EditorID? {
        didSet { if editor == nil { resumeUpdateWhenReady() } }
    }
    let discovery = Discovery()
    let icons = DeviceIcons()
    var login = SMAppService.mainApp.status
    var updater: SPUStandardUpdaterController?
    private let events = UpdateEvents()
    private var pendingInstall: (() -> Void)?
    var waitingToRelaunch: Bool { pendingInstall != nil }
    var isSaving = false {
        didSet { if !isSaving { resumeUpdateWhenReady() } }
    }
    private var stopped = false
    private var loaded = false
    private var monitors = [NSObjectProtocol]()
    private let network = NWPathMonitor()
    private var queue = [UUID]()
    private var active = [UUID: Task<Void, Never>]()
    private var retryTimer: Task<Void, Never>?
    private var scheduled: ContinuousClock.Instant?
    private var deadlines = [UUID: ContinuousClock.Instant]()
    private var pathChange: Task<Void, Never>?
    private var lastPath: NWPath?

    private var generations = [UUID: UUID]()
    private var counts = [UUID: Int]()
    private var attempted = Set<UUID>()
    private var established = Set<UUID>()
    private var uncertain = Set<UUID>()
    private var healthTimer: Task<Void, Never>?
    private var healthInterval: Int?
    private var checkAfterScan = false
    private var nextFullCheck = SuspendingClock.now
    private var waitingChecks = [UUID]()
    private var runningChecks = Set<UUID>()
    private var checkingServers = Set<String>()
    private var serverChecks = [String: Task<Bool, Never>]()
    private var previousDisk = [UUID: Volume]()
    private var staleSince = [UUID: ContinuousClock.Instant]()
    private var lastRepair = [UUID: ContinuousClock.Instant]()
    var readHealth: @Sendable (Volume) -> Volumes.Health = Volumes.health
    var reachable: @Sendable (Target) async -> Bool = Coordinator.reachableServer
    var ejectStale: @Sendable (Volume) async throws -> Void = Volumes.unmount
    var healthTimeout: Duration = .seconds(12)
    var repairGrace: Duration = .seconds(90)
    private var reserved = Set<String>()
    private var scanning = false
    private var rescan = false
    private var resumeAfterScan = false
    var showWindow: (() -> Void)?
    var items: [Share] { config.items }
    var connected: Int { items.filter { mounted($0) != nil }.count }
    func stage(_ s: Share) -> Stage { state[s.id] ?? .idle }
    func label(_ s: Share) -> String {
        if stage(s) == .idle && (config.suspended || config.paused.contains(s.id)) {
            return String(localized: "Pausiert")
        }
        if case .failed = stage(s), next[s.id] != nil { return String(localized: "Wartet auf Verbindung") }
        return stage(s).label
    }
    func statusIcon(_ s: Share) -> String {
        switch stage(s) {
        case .online: "checkmark.circle.fill"
        case .connecting, .queued, .disconnecting, .waiting: "clock"
        case .failed, .uncertain: "exclamationmark.triangle"
        default: "circle"
        }
    }
    func lookup(_ id: UUID) -> Share? { items.first { $0.id == id } }
    func mounted(_ s: Share) -> Volume? {
        let matches = volumes.filter { $0.target.key == s.target.key }
        guard matches.count == 1, let v = matches.first else { return nil }
        if let u = v.user, !u.isEmpty {
            let expected = s.account.map { users[$0] ?? "" } ?? "guest"
            if expected.isEmpty || !Self.sameUser(u, expected) { return nil }
        }
        return v
    }
    private var dragGrants: [UUID: FinderGrant] = [:]
    private var requestingDragAccess = false
    weak var sharesWindow: NSWindow?

    private func requestDragAccess(_ share: Share, root: URL) async {
        defer { requestingDragAccess = false }
        let id = share.id
        guard !stopped, let window = sharesWindow, window.isVisible, window.attachedSheet == nil,
            dragURL(id) == root, dragGrants[id] == nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = root
        panel.prompt = String(localized: "Zugriff erlauben")
        panel.message = root.lastPathComponent + "\n" + String(localized: "Erlaube den Lesezugriff und ziehe die Freigabe dann erneut in den Finder.")
        guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url else { return }
        guard Self.matchesRoot(url, root) else {
            problem = String(localized: "Bitte die verbundene Freigabe selbst auswählen.")
            return
        }
        let data = await Task.detached { try? FinderGrant.bookmark(url) }.value
        guard let item = lookup(id), item.target == share.target, item.account == share.account,
            dragURL(id) == root else { return }
        dragGrants[id] = FinderGrant(url, scoped: false)
        guard let data else {
            problem = String(localized: "Der Finder-Zugriff gilt nur für diese Sitzung.")
            return
        }
        saveBookmark(data, for: id)
    }

    func saveBookmark(_ data: Data, for id: UUID) {
        var change = config
        if change.finderBookmarks == nil { change.finderBookmarks = [:] }
        change.finderBookmarks?[id] = data
        _ = apply(change)
    }

    struct Restore: Equatable {
        let id: UUID
        let root: URL
        let data: Data
    }

    var restoreRequests: [Restore] {
        items.compactMap { s in
            guard let data = config.finderBookmarks?[s.id], stage(s) == .online,
                let disk = mounted(s) else { return nil }
            return Restore(id: s.id, root: disk.url, data: data)
        }
    }

    func restoreAccess() async {
        for request in restoreRequests {
            let id = request.id
            guard !Task.isCancelled, !stopped else { return }
            guard dragGrants[id] == nil else { continue }
            let grant = await Task.detached(priority: .utility) {
                FinderGrant.resolve(request.data, root: request.root)
            }.value
            guard !Task.isCancelled, !stopped, dragGrants[id] == nil,
                config.finderBookmarks?[id] == request.data, dragURL(id) == request.root,
                let grant else { continue }
            dragGrants[id] = grant
            if let refreshed = grant.renewed { saveBookmark(refreshed, for: id) }
        }
    }

    func closeFinderAccess() {
        dragGrants = [:]
    }

    func hasAccess(_ id: UUID) -> Bool { dragGrants[id] != nil }

    func authorizedDragURL(_ id: UUID) -> URL? {
        guard let root = dragURL(id), let share = lookup(id) else { return nil }
        if let url = dragGrants[id]?.url, Self.matchesRoot(url, root) { return url }
        guard !requestingDragAccess, sharesWindow != nil else { return nil }
        requestingDragAccess = true
        // End table tracking before presenting the user-selected directory sheet.
        Task { await requestDragAccess(share, root: root) }
        return nil
    }

    static func matchesRoot(_ url: URL, _ root: URL) -> Bool {
        url.isFileURL && url.standardizedFileURL.path == root.standardizedFileURL.path
    }

    func dragURL(_ id: UUID) -> URL? {
        // Recheck the kernel mount table (MNT_NOWAIT) only at drag start.
        // Never export an SMB address or a path now occupied by another share.
        guard let share = lookup(id), stage(share) == .online, let volume = mounted(share),
            volume.path.hasPrefix("/"), volume.path != "/", snapshot().contains(where: { volume.sameSource(as: $0) })
        else { return nil }
        return volume.url
    }
    static func sameUser(_ a: String, _ b: String) -> Bool {
        a.replacingOccurrences(of: ";", with: "\\").lowercased()
            == b.replacingOccurrences(of: ";", with: "\\").lowercased()
    }
    func isBlocked(_ s: Share) -> Bool { s.account.map(config.blocked.contains) ?? false }
    func window(_ share: Share? = nil) {
        if let share { selection = share.id }
        showWindow?()
    }
    func edit(_ s: Share? = nil) {
        window(s)
        if !showingSettings && editor == nil { editor = EditorID(share: s) }
    }
    func start() {
        guard !loaded else { return }
        loaded = true
        do {
            config = try store.read()
            icons.configure(items)
            var sid: SecuritySessionId = 0
            _ = SessionGetInfo(SecuritySessionId.max, &sid, nil)
            let session = "\(sid)-\(Self.boot())"
            config.begin(session)
            // A manual connection is not an instruction to mount on the next launch.
            config.manual.removeAll()
        } catch {
            readOnly = true
            problem = Issue.configuration.message
        }
        if let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
            let url = URL(string: feed), url.scheme == "https", url.host != nil,
            let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
            Data(base64Encoded: key)?.count == 32
        {
            updater = SPUStandardUpdaterController(
                startingUpdater: true, updaterDelegate: events, userDriverDelegate: nil)
        }
        let nc = NSWorkspace.shared.notificationCenter
        for n in [
            NSWorkspace.didWakeNotification, NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
            NSWorkspace.sessionDidBecomeActiveNotification,
        ] {
            monitors.append(
                nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor in
                        self?.refresh(
                            resume: n == NSWorkspace.didWakeNotification
                                || n == NSWorkspace.sessionDidBecomeActiveNotification)
                    }
                })
        }
        network.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self, !self.stopped else { return }
                guard self.lastPath != path else { return }
                self.lastPath = path
                self.serverChecks.removeAll()
                for id in self.runningChecks where self.active[id] == nil { self.generations[id] = nil }
                self.pathChange?.cancel()
                self.online = path.status == .satisfied
                for s in self.items where self.mounted(s) != nil { self.uncertain.insert(s.id) }
                if !self.online {
                    self.refresh()
                    return
                }
                self.pathChange = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(750))
                    if !Task.isCancelled { self?.refresh(resume: true) }
                }
            }
        }
        Task {
            await loadUsers()
            network.start(queue: DispatchQueue(label: "DockOnce.Net"))
            refresh()
        }
    }
    private static func boot() -> Int {
        var time = timeval()
        var size = MemoryLayout<timeval>.size
        sysctlbyname("kern.boottime", &time, &size, nil, 0)
        return time.tv_sec
    }
    func stop() {
        stopped = true
        pendingInstall = nil
        alerts?.stop()
        closeFinderAccess()
        healthTimer?.cancel()
        for task in serverChecks.values { task.cancel() }
        serverChecks.removeAll()
        network.cancel()
        retryTimer?.cancel()
        pathChange?.cancel()
        discovery.stop()
        discovery.endRecheck()
        for s in items {
            cancel(s.id)
        }
        monitors.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
    }
    func loadUsers() async {
        for (id, server) in config.retained ?? [:] {
            if let info = try? await vault.read(id, server: server) { users[id] = info.user }
        }
        var loadedAccounts = Set<UUID>()
        for s in items {
            if let id = s.account, loadedAccounts.insert(id).inserted,
                let info = try? await vault.read(id, server: s.target.server)
            {
                users[id] = info.user
            }
        }
    }
    var loginBusy = false
    var loginIssue: String?

    // Consume this default once, even when macOS requires approval or registration fails.
    func needsInitialLoginRegistration(_ defaults: UserDefaults) -> Bool {
        let key = "didInitializeLoginItem"
        guard !defaults.bool(forKey: key) else { return false }
        defaults.set(true, forKey: key)
        return login == .notRegistered
    }

    func setLogin(_ enable: Bool) {
        guard !loginBusy else { return }
        loginBusy = true
        loginIssue = nil
        Task {
            defer { loginBusy = false }
            do {
                if enable {
                    try SMAppService.mainApp.register()
                } else {
                    try await SMAppService.mainApp.unregister()
                }
            } catch {
                loginIssue = String(localized: "Das Anmeldeobjekt konnte nicht geändert werden.")
            }
            login = SMAppService.mainApp.status
        }
    }
    func updates() {
        guard let updater else { return }
        performUpdateCheck { updater.checkForUpdates(nil) }
    }

    func performUpdateCheck(_ check: () -> Void) {
        guard !waitingToRelaunch else { return }
        NSApp.activate()
        check()
    }

    // Only unfinished edits and sheets need to hold up Sparkle. Network jobs
    // are cancelled in applicationWillTerminate, once termination is certain.
    func deferRelaunchIfNeeded(_ install: @escaping () -> Void) -> Bool {
        guard showingSettings || editor != nil || isSaving || sharesWindow?.attachedSheet != nil
        else { return false }
        pendingInstall = install
        showingSettings = false
        if editor != nil || sharesWindow?.attachedSheet != nil {
            NSApp.activate()
            sharesWindow?.makeKeyAndOrderFront(nil)
        }
        resumeUpdateWhenReady()
        return true
    }

    func cancelDeferredRelaunch() { pendingInstall = nil }

    func resumeUpdateWhenReady() {
        guard waitingToRelaunch else { return }
        // Leave the sheet dismissal / save callback before reentering Sparkle.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.stopped, !self.isSaving, self.editor == nil,
                !self.showingSettings, self.sharesWindow?.attachedSheet == nil else { return }
            guard let install = self.pendingInstall else { return }
            self.pendingInstall = nil
            install()
        }
    }

    @discardableResult private func apply(_ proposed: Config) -> Bool {
        var value = proposed
        let invalid = Set(config.items.compactMap { old -> UUID? in
            guard let new = value.items.first(where: { $0.id == old.id }),
                new.target == old.target, new.account == old.account else { return old.id }
            return nil
        })
        for id in invalid { value.finderBookmarks?[id] = nil }
        guard !readOnly else { return false }
        if config == value { return true }
        do {
            try store.write(value)
            let changedShares = value.items != items
            config = value
            if loaded && changedShares {
                icons.configure(items)
                scheduleHealth()
            }
            for id in invalid {
                dragGrants[id] = nil
                alerts?.forget(id)
            }
            return true
        } catch {
            problem = Issue.configuration.message
            return false
        }
    }
    private func updateVolumes(_ result: [Volume]) {
        guard volumes != result else { return }
        volumes = result
        dragGrants = dragGrants.filter { id, grant in
            guard let share = lookup(id), let disk = mounted(share) else { return false }
            return Self.matchesRoot(grant.url, disk.url)
        }
    }

    func refresh(resume: Bool = false) {
        guard !stopped else { return }
        resumeAfterScan = resumeAfterScan || resume
        if scanning {
            rescan = true
            return
        }
        scanning = true
        Task {
            let result = await scan()
            guard !stopped else { return }
            updateVolumes(result)
            let wake = resumeAfterScan
            resumeAfterScan = false
            scanning = false
            let inspect = checkAfterScan || wake
            checkAfterScan = false
            let fullCheck = wake || (inspect && (uncertain.isEmpty || SuspendingClock.now >= nextFullCheck))
            if fullCheck { nextFullCheck = SuspendingClock.now.advanced(by: .seconds(120)) }
            if inspect { serverChecks.removeAll() }
            for s in items {
                reconcile(s, wake: wake)
                if fullCheck && stage(s) == .online { probe(s) }
            }
            scheduleHealth()
            if rescan {
                rescan = false
                refresh()
            }
        }
    }
    func reconcile(_ s: Share, wake: Bool, didMount: Bool = false) {
        let id = s.id
        guard active[id] == nil, stage(s) != .disconnecting, !stopped else { return }
        let monitoring = !config.suspended && !config.paused.contains(id)
        if !monitoring { alerts?.forget(id) }
        if let disk = mounted(s) {
            if previousDisk[id] != disk {
                staleSince[id] = nil
                lastRepair[id] = nil
                if previousDisk[id] != nil {
                    alerts?.forget(id)
                    uncertain.remove(id)
                }
                previousDisk[id] = disk
            }
            if stage(s) == .failed(.busy) { return }
            if deadlines[id] != nil || queue.contains(id) { cancel(id) }
            // Keep an already mounted share eligible for reconnect independently of launch.
            if !s.onStart && !config.paused.contains(id) { config.manual.insert(id) }
            established.insert(id)
            counts[id] = 0
            attempted.insert(id)
            if !online || uncertain.contains(id) {
                state[id] = .uncertain
                if !online && monitoring {
                    uncertain.insert(id)
                    alerts?.unavailable(s)
                }
                if online && !config.suspended && !config.paused.contains(id) { probe(s) }
            } else {
                state[id] = .online
                if monitoring { alerts?.available(id, recovered: didMount && s.reconnect ? s : nil) }
            }
            return
        }
        if monitoring { alerts?.unavailable(s) }
        previousDisk[id] = nil
        staleSince[id] = nil
        lastRepair[id] = nil
        uncertain.remove(id)
        if volumes.contains(where: { $0.target.key == s.target.key }) {
            state[id] = .failed(.conflict)
            return
        }
        if established.remove(id) != nil || stage(s) == .failed(.busy) { state[id] = .idle }
        if isBlocked(s) {
            state[id] = .failed(.auth)
            return
        }
        guard config.wants(s), !readOnly else {
            if stage(s) == .online || stage(s) == .waiting || stage(s) == .uncertain { state[id] = .idle }
            return
        }
        if stage(s) == .failed(.conflict), deadlines[id] == nil {
            state[id] = .idle
        }
        if case .failed = stage(s), deadlines[id] == nil { return }
        if !online {
            clearRetry(id)
            queue.removeAll { $0 == id }
            state[id] = .waiting
            return
        }
        if deadlines[id] != nil {
            guard wake else { return }
            clearRetry(id)
        }
        if !attempted.contains(id) || s.reconnect || stage(s) == .failed(.locked) {
            enqueue(s)
        } else if stage(s) == .waiting {
            state[id] = .idle
        }
    }
    private func monitored(_ s: Share) -> Bool {
        !stopped && online && !config.suspended && !config.paused.contains(s.id)
            && mounted(s) != nil && active[s.id] == nil && stage(s) != .disconnecting
    }

    // One coalescing timer for the entire app, suspended during system sleep.
    private func scheduleHealth() {
        let watched = items.filter { monitored($0) }
        let seconds: Int? = watched.isEmpty ? nil : (watched.contains { uncertain.contains($0.id) } ? 20 : 120)
        if seconds == nil {
            nextFullCheck = .now
            serverChecks.removeAll()
        }
        guard seconds != healthInterval else { return }
        healthTimer?.cancel()
        healthInterval = seconds
        guard let seconds else { return }
        healthTimer = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(seconds), tolerance: .seconds(seconds / 10), clock: .suspending)
            } catch { return }
            guard let self, !Task.isCancelled else { return }
            healthInterval = nil
            checkAfterScan = true
            refresh()
        }
    }

    // A timed-out system call still owns its slot until it really exits.
    // Never queue a second blocking call for the same mount.
    private func probe(_ s: Share) {
        guard monitored(s), !runningChecks.contains(s.id), !waitingChecks.contains(s.id) else { return }
        waitingChecks.append(s.id)
        drainChecks()
    }

    private func drainChecks() {
        while runningChecks.count < 2, !waitingChecks.isEmpty {
            guard let index = waitingChecks.firstIndex(where: { id in
                guard let share = lookup(id) else { return true }
                return !checkingServers.contains(share.target.server)
            }) else { return }
            let id = waitingChecks.remove(at: index)
            guard let s = lookup(id), monitored(s), let disk = mounted(s) else { continue }
            let token = UUID()
            runningChecks.insert(id)
            checkingServers.insert(s.target.server)
            generations[id] = token
            let timeout = Task { [weak self, healthTimeout] in
                do { try await Task.sleep(for: healthTimeout, clock: .suspending) } catch { return }
                guard let self, generations[id] == token, monitored(s), mounted(s) == disk else { return }
                generations[id] = nil
                staleSince[id] = nil
                markUncertain(s)
            }
            Task { [weak self, readHealth] in
                let result = await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .utility).async {
                        continuation.resume(returning: readHealth(disk))
                    }
                }
                timeout.cancel()
                guard let self else { return }
                defer {
                    runningChecks.remove(id)
                    checkingServers.remove(s.target.server)
                    drainChecks()
                    scheduleHealth()
                }
                guard generations[id] == token, monitored(s), mounted(s) == disk else { return }
                if result == .changed {
                    staleSince[id] = nil
                    markUncertain(s)
                    return
                }
                // During recovery, require both a reachable server and a successful
                // mount check. A TCP handshake alone cannot validate a session.
                let server = s.target.server
                // One short, credential-free reachability check per server per cycle.
                let check = serverChecks[server] ?? Task { [reachable] in await reachable(s.target) }
                serverChecks[server] = check
                let serverUp = await check.value
                guard generations[id] == token, let current = lookup(id), monitored(current),
                    mounted(current) == disk, snapshot().contains(where: { disk.sameSource(as: $0) })
                else { return }
                guard result == .responsive, serverUp else {
                    markUncertain(current)
                    if result == .stale && serverUp {
                        await repairIfSafe(current, disk)
                    } else { staleSince[id] = nil }
                    return
                }
                guard uncertain.contains(id) else { return }
                staleSince[id] = nil
                uncertain.remove(id)
                state[id] = .online
                alerts?.available(id, recovered: current.reconnect && config.wants(current) ? current : nil)
            }
        }
    }

    private func markUncertain(_ s: Share) {
        uncertain.insert(s.id)
        state[s.id] = .uncertain
        alerts?.unavailable(s)
        scheduleHealth()
    }

    private func repairIfSafe(_ s: Share, _ disk: Volume) async {
        let id = s.id
        guard s.reconnect, config.wants(s), !readOnly, !isSaving, disk.mountID != nil else { return }
        let now = ContinuousClock.now
        guard let first = staleSince[id] else { staleSince[id] = now; return }
        guard first.duration(to: now) >= repairGrace,
            lastRepair[id].map({ $0.duration(to: now) >= .seconds(300) }) ?? true else { return }
        lastRepair[id] = now
        // Normal, no-UI eject only. If macOS refuses (e.g. open files),
        // leave the original mount in place. Only remount after a fresh scan.
        state[id] = .disconnecting
        do { try await ejectStale(disk) } catch { staleSince[id] = nil }
        guard !stopped, lookup(id) != nil, state[id] == .disconnecting else { return }
        state[id] = .uncertain
        refresh()
    }

    nonisolated static func reachableServer(_ target: Target) async -> Bool {
        guard let port = NWEndpoint.Port(rawValue: UInt16(target.port)) else { return false }
        let connection = NWConnection(host: .init(target.host), port: port, using: .tcp)
        let (results, stream) = AsyncStream<Bool>.makeStream()
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: stream.yield(true)
            case .failed, .cancelled: stream.finish()
            default: break
            }
        }
        let timeout = Task {
            try? await Task.sleep(for: .seconds(5))
            stream.finish()
        }
        defer { timeout.cancel(); connection.cancel(); stream.finish() }
        connection.start(queue: .global(qos: .utility))
        for await success in results { return success }
        return false
    }

    func check(_ s: Share) {
        serverChecks[s.target.server] = nil
        uncertain.insert(s.id)
        probe(s)
        refresh()
    }
    func setAutomation(_ id: UUID, onStart: Bool? = nil, reconnect: Bool? = nil) {
        guard !readOnly, !isSaving, let index = items.firstIndex(where: { $0.id == id }) else { return }
        var change = config
        if let onStart { change.items[index].onStart = onStart }
        if let reconnect { change.items[index].reconnect = reconnect }
        let item = change.items[index]
        guard item != items[index] else { return }
        if !item.onStart, !change.paused.contains(id), mounted(item) != nil || active[id] != nil {
            change.manual.insert(id)
        }
        guard apply(change) else { return }
        if !item.reconnect { staleSince[id] = nil }
        // Never interrupt a mount or unmount, or clear a user's pause.
        guard active[id] == nil, mounted(item) == nil, stage(item) != .disconnecting else { return }
        if !config.wants(item) || (!item.reconnect && attempted.contains(id)) {
            clearRetry(id)
            queue.removeAll { $0 == id }
            counts[id] = 0
            if stage(item) == .waiting || stage(item) == .queued { state[id] = .idle }
        } else if reconnect == true {
            if case .failed(let issue) = stage(item),
                Retry.delay(0, for: issue, automatic: true) != nil
            {
                state[id] = .idle
            }
            reconcile(item, wake: false)
        }
    }

    func connect(_ s: Share) {
        guard !isBlocked(s), !readOnly, active[s.id] == nil, stage(s) != .disconnecting else { return }
        var change = config
        change.paused.remove(s.id)
        change.manual.insert(s.id)
        guard apply(change) else { return }
        alerts?.forget(s.id)
        cancel(s.id)
        counts[s.id] = 0
        attempted.remove(s.id)
        state[s.id] = .idle
        if mounted(s) != nil {
            reconcile(s, wake: true)
            return
        }
        if online { enqueue(s) } else { state[s.id] = .waiting }
    }
    func all() {
        if config.suspended { suspend(false) }
        for s in items where !isBlocked(s) { connect(s) }
    }
    func suspend(_ flag: Bool) {
        var change = config
        change.suspended = flag
        guard apply(change) else { return }
        if flag {
            for s in items {
                alerts?.forget(s.id)
                staleSince[s.id] = nil
                if runningChecks.contains(s.id), active[s.id] == nil { generations[s.id] = nil }
            }
        }
        for s in items where mounted(s) == nil {
            cancel(s.id)
            state[s.id] = .idle
        }
        refresh(resume: true)
    }
    func pause(_ s: Share, unmount: Bool = false) {
        var change = config
        change.paused.insert(s.id)
        change.manual.remove(s.id)
        guard apply(change) else { return }
        alerts?.forget(s.id)
        cancel(s.id)
        state[s.id] = .idle
        guard unmount, let volume = mounted(s) else {
            refresh()
            return
        }
        state[s.id] = .disconnecting
        Task {
            do {
                try await Volumes.unmount(volume)
                state[s.id] = .idle
            } catch { state[s.id] = .failed(.busy) }
            refresh()
        }
    }
    private func cancel(_ id: UUID) {
        generations[id] = nil
        queue.removeAll { $0 == id }
        clearRetry(id)
        waitingChecks.removeAll { $0 == id }
        staleSince[id] = nil
        previousDisk[id] = nil
        lastRepair[id] = nil
        active.removeValue(forKey: id)?.cancel()
    }
    func reserve(_ server: String) throws {
        guard reserved.count + active.count < 2, !reserved.contains(server),
            !active.keys.contains(where: { lookup($0)?.target.server == server })
        else { throw Issue.busy }
        reserved.insert(server)
    }
    func release(_ server: String) {
        reserved.remove(server)
        pump()
    }
    private func enqueue(_ s: Share) {
        if active[s.id] == nil && !queue.contains(s.id) {
            queue.append(s.id)
            state[s.id] = .queued
        }
        pump()
    }
    private func pump() {
        guard !stopped, online else { return }
        while active.count + reserved.count < 2 {
            let held = Set(active.keys.compactMap { lookup($0)?.target.server }).union(reserved)
            guard let i = queue.firstIndex(where: { !held.contains(lookup($0)?.target.server ?? "") }) else {
                break
            }
            let id = queue.remove(at: i)
            guard let s = lookup(id), !isBlocked(s), !config.paused.contains(id) else { continue }
            let gen = UUID()
            generations[id] = gen
            state[id] = .connecting
            attempted.insert(id)
            active[id] = Task {
                var didMount = false
                var failure: Issue?
                do {
                    var secret: Secret?
                    if let account = s.account {
                        secret = try await vault.read(account, server: s.target.server)
                        users[account] = secret?.user
                    }
                    try Task.checkCancellation()
                    let before = await scan()
                    if !before.contains(where: { $0.target.key == s.target.key }) {
                        _ = try await mountVolume(s.target, secret)
                        didMount = true
                    }
                } catch { failure = (error as? Issue) ?? .cancelled }
                let actual = await scan()
                guard generations[id] == gen else {
                    refresh()
                    pump()
                    return
                }
                active[id] = nil
                updateVolumes(actual)
                guard let current = lookup(id) else {
                    pump()
                    return
                }
                if mounted(current) != nil {
                    state[id] = .online
                    reconcile(current, wake: false, didMount: didMount)
                    scheduleHealth()
                } else {
                    failed(current, failure ?? .conflict)
                }
                pump()
            }
        }
    }
    private func failed(_ s: Share, _ issue: Issue) {
        let id = s.id
        state[id] = .failed(issue)
        if issue == .auth || issue == .account, let a = s.account {
            var change = config
            change.blocked.insert(a)
            if !apply(change) { config.blocked.insert(a) }
            for item in items where item.account == a && mounted(item) == nil {
                cancel(item.id)
                state[item.id] = .failed(issue)
            }
            return
        }
        let count = counts[id] ?? 0
        guard config.wants(s), let delay = Retry.delay(count, for: issue, automatic: s.reconnect) else { return }
        if issue == .locked { attempted.remove(id) }
        if !online {
            state[id] = .waiting
            return
        }
        let wait = Double(delay) * Double.random(in: 0.93...1)
        let deadline = ContinuousClock.now.advanced(by: .seconds(wait))
        let date = Date().addingTimeInterval(wait)
        var group = [s]
        // A transport failure also affects queued shares on the same host and port.
        // Never propagate account, permissions or path errors to other shares.
        if issue == .offline || issue == .timeout {
            let peers = queue.compactMap { lookup($0) }.filter {
                $0.target.server == s.target.server && $0.reconnect && config.wants($0)
            }
            let ids = Set(peers.map(\.id))
            queue.removeAll { ids.contains($0) }
            group += peers
        }
        for item in group {
            counts[item.id] = min(count + 1, 5)
            state[item.id] = .failed(issue)
            deadlines[item.id] = deadline
            next[item.id] = date
        }
        scheduleRetry()
    }

    private func clearRetry(_ id: UUID) {
        guard deadlines.removeValue(forKey: id) != nil else { return }
        next[id] = nil
        scheduleRetry()
    }

    private func scheduleRetry() {
        guard !stopped else { return }
        let earliest = deadlines.values.min()
        guard scheduled != earliest else { return }
        retryTimer?.cancel()
        scheduled = earliest
        guard let earliest else {
            retryTimer = nil
            return
        }
        retryTimer = Task { [weak self] in
            do { try await Task.sleep(until: earliest, tolerance: .milliseconds(500), clock: .continuous) } catch
            { return }
            guard let self, !Task.isCancelled, self.scheduled == earliest else { return }
            self.scheduled = nil
            let now = ContinuousClock.now
            for (id, deadline) in self.deadlines where deadline <= now {
                self.deadlines[id] = nil
                self.next[id] = nil
                if case .failed = self.state[id] { self.state[id] = .idle }
            }
            self.scheduleRetry()
            self.refresh()
        }
    }
    func save(
        _ changes: [Share], credential: Secret?, replace: UUID?, connectNow: Bool = false,
        removing: Set<UUID> = []
    ) async throws {
        guard !isSaving, !readOnly, !changes.isEmpty || !removing.isEmpty,
            removing.isSubset(of: Set(items.map(\.id))),
            removing.isDisjoint(with: changes.map(\.id)),
            !changes.isEmpty || (credential == nil && replace == nil)
        else { throw Issue.configuration }
        isSaving = true
        defer { isSaving = false }
        let previous = Set(changes.compactMap { lookup($0.id)?.account })
        let fresh = credential == nil ? nil : UUID()
        if let credential, let fresh {
            guard changes.allSatisfy({ $0.target.server == credential.server }) else { throw Issue.account }
            try await vault.insert(credential, id: fresh)
        }
        var copy = config
        let removed = copy.items.filter { removing.contains($0.id) }
        copy.items.removeAll { removing.contains($0.id) }
        copy.manual.subtract(removing)
        copy.paused.subtract(removing)
        var affected = Set(changes.map(\.id))
        if let replace, let fresh {
            copy.blocked.remove(replace)
            for i in copy.items.indices where copy.items[i].account == replace {
                copy.items[i].account = fresh
                affected.insert(copy.items[i].id)
            }
        }
        for var s in changes {
            if let fresh { s.account = fresh }
            if let account = s.account { copy.retained?[account] = nil }
            if lookup(s.id) == nil, mounted(s) != nil { copy.manual.insert(s.id) }
            if let old = lookup(s.id), old.target.key != s.target.key {
                copy.paused.remove(s.id)
                copy.manual.remove(s.id)
            }
            if connectNow {
                copy.manual.insert(s.id)
                copy.paused.remove(s.id)
            }
            if let i = copy.items.firstIndex(where: { $0.id == s.id }) {
                copy.items[i] = s
            } else {
                copy.items.append(s)
            }
        }
        // Removing a checkbox only stops managing the share. Keep saved accounts
        // and leave any existing Finder mounts untouched.
        for item in removed {
            if let account = item.account, !copy.items.contains(where: { $0.account == account }) {
                if copy.retained == nil { copy.retained = [:] }
                copy.retained?[account] = item.target.server
            }
        }
        guard Set(copy.items.map(\.target.key)).count == copy.items.count, apply(copy) else {
            if let fresh { try? await vault.remove(fresh) }
            throw Set(copy.items.map(\.target.key)).count == copy.items.count
                ? Issue.configuration : Issue.duplicate
        }
        if let fresh { users[fresh] = credential?.user }
        for id in removing {
            cancel(id)
            state[id] = nil
            counts[id] = nil
            attempted.remove(id)
            established.remove(id)
            uncertain.remove(id)
        }
        if let first = changes.first { selection = first.id }
        for id in affected {
            alerts?.forget(id)
            cancel(id)
            attempted.remove(id)
            counts[id] = 0
            state[id] = .idle
        }
        if !removing.isEmpty { pump() }
        for id in previous where !items.contains(where: { $0.account == id }) { await discard(id) }
        refresh()
    }
    func discard(_ id: UUID) async {
        guard !items.contains(where: { $0.account == id }) else { return }
        do {
            try await vault.remove(id)
            users[id] = nil
            var change = config
            change.retained?[id] = nil
            change.blocked.remove(id)
            if change != config { _ = apply(change) }
        } catch { problem = String(localized: "Der Schlüsselbundeintrag konnte nicht entfernt werden.") }
    }
    func remove(_ s: Share, delete: Bool) {
        guard !isSaving else { return }
        var change = config
        change.items.removeAll { $0.id == s.id }
        change.paused.remove(s.id)
        change.manual.remove(s.id)
        state[s.id] = nil
        counts[s.id] = nil
        established.remove(s.id)
        attempted.remove(s.id)
        uncertain.remove(s.id)
        if let a = s.account, !change.items.contains(where: { $0.account == a }) {
            if change.retained == nil { change.retained = [:] }
            change.retained?[a] = s.target.server
        }
        guard apply(change) else { return }
        cancel(s.id)
        if selectedID == s.id { selectedID = nil }
        if let id = s.account, delete { Task { await discard(id) } }
        pump()
    }
    func open(_ s: Share) {
        guard let volume = mounted(s) else { return }
        Task {
            do {
                guard (await scan()).contains(volume), mounted(s) == volume,
                    NSWorkspace.shared.open(volume.finderURL)
                else { throw Issue.unavailableShare }
            } catch {
                problem = Issue.unavailableShare.message
                window(s)
            }
        }
    }
}


// Retain a resolved security scope only while the shares window is in use.
private final class FinderGrant: Sendable {
    let url: URL
    let scoped: Bool
    let renewed: Data?
    init(_ url: URL, scoped: Bool, renewed: Data? = nil) {
        self.url = url
        self.scoped = scoped
        self.renewed = renewed
    }
    deinit { if scoped { url.stopAccessingSecurityScopedResource() } }

    static func bookmark(_ url: URL) throws -> Data {
        try url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
            includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    static func resolve(_ data: Data, root: URL) -> FinderGrant? {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data,
            options: [.withSecurityScope, .withoutUI, .withoutMounting],
            relativeTo: nil, bookmarkDataIsStale: &stale),
            url.isFileURL, url.standardizedFileURL.path == root.standardizedFileURL.path,
            url.startAccessingSecurityScopedResource() else { return nil }
        return FinderGrant(url, scoped: true, renewed: stale ? try? bookmark(url) : nil)
    }
}
