import AppKit
import Network
import UniformTypeIdentifiers
import dnssd

struct Device: Identifiable {
    let name: String
    let domain: String
    let index: UInt32
    var server: String?
    var model: String?
    var id: String { "\(index)|\(domain)|\(name)" }
    var modelType: UTType? {
        guard let model, !model.isEmpty, model.utf8.count < 64,
            let type = UTType(tag: model, tagClass: UTTagClass(rawValue: "com.apple.device-model-code"),
                conformingTo: nil), type.isDeclared else { return nil }
        return type
    }
    @MainActor static func icon(for code: String) -> NSImage? {
        Device(name: "", domain: "", index: 0, model: code).icon
    }
    @MainActor var icon: NSImage? {
        if let modelType { return NSWorkspace.shared.icon(for: modelType) }
        guard let model else { return nil }
        let symbol: String
        switch model.lowercased() {
        case let id where id.hasPrefix("macmini"): symbol = "macmini"
        case let id where id.hasPrefix("macbook"): symbol = "laptopcomputer"
        case let id where id.hasPrefix("imac"): symbol = "desktopcomputer"
        case let id where id.hasPrefix("mac"): symbol = "desktopcomputer"
        default: return nil
        }
        return NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    }
}

/// Keep display metadata only for saved shares. It never determines the connection address.
@MainActor @Observable final class DeviceIcons {
    private let defaults: UserDefaults
    private let key = "shareDeviceModels"
    private let nameKey = "shareDeviceNames"
    private var names = [String: String]()
    private var codes = [String: String]()
    private var configured = [UUID: String]()

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func configure(_ shares: [Share]) {
        let saved = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        let titles = defaults.dictionary(forKey: nameKey) as? [String: String] ?? [:]
        for share in shares where configured[share.id] == nil && names[share.target.server] == nil {
            names[share.target.server] = titles[share.id.uuidString]
        }
        for share in shares where configured[share.id] == nil && codes[share.target.server] == nil {
            if let code = saved[share.id.uuidString], Device.icon(for: code) != nil {
                codes[share.target.server] = code
            }
        }
        let previous = Set(configured.values)
        configured = Dictionary(uniqueKeysWithValues: shares.map { ($0.id, $0.target.server) })
        for server in previous.subtracting(configured.values) { codes[server] = nil; names[server] = nil }
        persist()
    }

    private func persist() {
        var titles = [String: String]()
        for (id, server) in configured { titles[id.uuidString] = names[server] }
        if titles != (defaults.dictionary(forKey: nameKey) as? [String: String] ?? [:]) {
            defaults.set(titles, forKey: nameKey)
        }
        var saved = [String: String]()
        for (id, server) in configured { saved[id.uuidString] = codes[server] }
        if saved != (defaults.dictionary(forKey: key) as? [String: String] ?? [:]) {
            defaults.set(saved, forKey: key)
        }
    }

    func remember(_ device: Device) {
        guard let server = device.server else { return }
        let title = device.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty && !title.contains(where: { $0.isNewline }) { names[server] = title }
        if let code = device.model, code.utf8.count < 64, device.icon != nil { codes[server] = code }
        if configured.values.contains(server) { persist() }
    }

    func name(for server: String) -> String? { names[server] }
    func code(for server: String) -> String? { codes[server] }
    func image(for server: String) -> NSImage? {
        guard let code = codes[server] else { return nil }
        return Device.icon(for: code)
    }

    func lookup(_ servers: Set<String>) async {
        let missing = servers.filter { (codes[$0] == nil || names[$0] == nil) && URL(string: $0)?.host?.hasSuffix(".local") == true }
        guard !missing.isEmpty, !Task.isCancelled else { return }
        let browser = Discovery()
        browser.onDevice = { [weak self] device in
            if let server = device.server, missing.contains(server) { self?.remember(device) }
        }
        browser.start()
        defer { browser.stop() }
        try? await Task.sleep(for: .seconds(4))
    }
}

// Macs can publish a TXT record without advertising a browsable device-info service.
@MainActor private final class ModelQuery {
    private var ref: DNSServiceRef?
    private var timeout: Task<Void, Never>?
    private var completion: ((String) -> Void)?

    func start(_ device: Device, completion: @escaping (String) -> Void) {
        var name = [CChar](repeating: 0, count: Int(kDNSServiceMaxDomainName))
        guard DNSServiceConstructFullName(&name, device.name, "_device-info._tcp", device.domain) == 0 else { return }
        let status = DNSServiceQueryRecord(&ref, 0, device.index, name, UInt16(kDNSServiceType_TXT),
            UInt16(kDNSServiceClass_IN), { _, flags, _, error, _, _, _, count, bytes, _, context in
                guard error == 0, flags & UInt32(kDNSServiceFlagsAdd) != 0, let bytes, let context else { return }
                var length: UInt8 = 0
                guard let ptr = TXTRecordGetValuePtr(count, bytes, "model", &length),
                    (1...63).contains(length),
                    let model = String(bytes: UnsafeRawBufferPointer(start: ptr, count: Int(length)), encoding: .utf8)
                else { return }
                let query = Unmanaged<ModelQuery>.fromOpaque(context).takeUnretainedValue()
                Task { @MainActor in
                    query.completion?(model)
                    query.stop()
                }
            }, Unmanaged.passUnretained(self).toOpaque())
        guard status == 0, let ref else { return }
        guard DNSServiceSetDispatchQueue(ref, .main) == 0 else { stop(); return }
        self.completion = completion
        // Keep the callback context alive until cancellation or timeout, even if
        // the owner disappears before it can call stop().
        timeout = Task { [self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            stop()
        }
    }

    func stop() {
        completion = nil
        timeout?.cancel()
        timeout = nil
        if let ref { DNSServiceRefDeallocate(ref); self.ref = nil }
    }
}

private final class Answer {
    var server: String?
}
private func resolve(_ d: Device) -> String? {
    let result = Answer()
    var ref: DNSServiceRef?
    let code = DNSServiceResolve(
        &ref, 0, d.index, d.name, "_smb._tcp", d.domain,
        { _, _, _, error, _, target, port, _, _, opaque in
            guard error == 0, let opaque, let target else { return }
            let host = String(cString: target)
            let raw = "smb://\(host):\(UInt16(bigEndian:port))"
            if let t = try? Target.parse(raw), t.share.isEmpty {
                Unmanaged<Answer>.fromOpaque(opaque).takeUnretainedValue().server = t.server
            }
        }, Unmanaged.passUnretained(result).toOpaque())
    guard code == 0, let ref else { return nil }
    defer { DNSServiceRefDeallocate(ref) }
    var fd = pollfd(fd: DNSServiceRefSockFD(ref), events: Int16(POLLIN), revents: 0)
    if poll(&fd, 1, 3000) > 0 { _ = DNSServiceProcessResult(ref) }
    return result.server
}

@MainActor @Observable final class Discovery {
    var devices: [Device] = []
    @ObservationIgnored var onDevice: ((Device) -> Void)?
    private(set) var denied = false
    private var recheck: NWBrowser?

    // Only recheck a previous Bonjour refusal. Opening Settings must not cause a first prompt.
    func recheckIfDenied() {
        guard denied, recheck == nil else { return }
        let browser = NWBrowser(for: .bonjour(type: "_smb._tcp", domain: "local."), using: .tcp)
        recheck = browser
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            Task { @MainActor in
                guard let self, let browser, self.recheck === browser else { return }
                switch state {
                case .ready: self.denied = false
                case .waiting, .failed: break
                default: return
                }
                self.endRecheck()
            }
        }
        browser.start(queue: .main)
    }
    func endRecheck() {
        recheck?.cancel()
        recheck = nil
    }
    func recordAccess(_ error: NWError?) {
        denied = error == .dns(Int32(kDNSServiceErr_PolicyDenied))
        if denied { searching = false }
    }
    var searching = false
    private var browsers = [NWBrowser]()
    private var tasks = [Task<Void, Never>]()
    private var resolving = [String: Task<Void, Never>]()
    private var modelQueries = [String: ModelQuery]()
    private var generation = UUID()
    func stop() {
        generation = UUID()
        browsers.forEach { $0.cancel() }
        browsers.removeAll()
        tasks.forEach { $0.cancel() }
        tasks.removeAll()
        resolving.values.forEach { $0.cancel() }
        resolving.removeAll()
        devices.removeAll()
        modelQueries.values.forEach { $0.stop() }
        modelQueries.removeAll()
        searching = false
    }
    func start(smbOnly: Bool = false) {
        stop()
        let token = generation
        endRecheck()
        denied = false
        searching = true
        tasks.append(
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                if self?.generation == token { self?.searching = false }
            })
        let type = "_smb._tcp"
        if #available(macOS 26, *) {
            tasks.append(
                Task { [weak self] in
                    let browser = NetworkBrowser(
                        for: .bonjour(type, domain: "local.", includeTxtRecord: true))
                    browser.onStateUpdate { [weak self] _, state in
                        guard self?.generation == token else { return }
                        switch state {
                        case .ready: self?.recordAccess(nil)
                        case .waiting(let error), .failed(let error): self?.recordAccess(error)
                        default: break
                        }
                    }
                    do {
                        try await browser.run { entries in
                            self?.receive(entries.map(\.result), token, smbOnly: smbOnly)
                        }
                    } catch let error as NWError {
                        if self?.generation == token { self?.recordAccess(error) }
                    } catch {}
                })
        } else {
            let b = NWBrowser(for: .bonjourWithTXTRecord(type: type, domain: "local."), using: .tcp)
            b.browseResultsChangedHandler = { [weak self] results, _ in
                Task { @MainActor in self?.receive(Array(results), token, smbOnly: smbOnly) }
            }
            b.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard self?.generation == token else { return }
                    switch state {
                    case .ready: self?.recordAccess(nil)
                    case .waiting(let e), .failed(let e): self?.recordAccess(e)
                    default: break
                    }
                }
            }
            browsers.append(b)
            b.start(queue: .main)
        }
    }
    private func receive(_ results: [NWBrowser.Result], _ token: UUID, smbOnly: Bool) {
        guard token == generation else { return }
        var found = [Device]()
        for r in results {
            guard case .service(let name, _, let domain, let interface) = r.endpoint else { continue }
            var d = Device(
                name: name, domain: domain, index: UInt32(interface?.index ?? r.interfaces.first?.index ?? 0))
            if case .bonjour(let txt) = r.metadata, let data = txt.getEntry(for: "model")?.data {
                d.model = String(data: data, encoding: .utf8)
            }
            if !found.contains(where: { $0.id == d.id }) { found.append(d) }
        }
        if !found.isEmpty { recordAccess(nil) }
        let known = Dictionary(uniqueKeysWithValues: devices.map { ($0.id, $0) })
        let live = Set(found.map(\.id))
        for id in resolving.keys where !live.contains(id) { resolving.removeValue(forKey: id)?.cancel() }
        for id in modelQueries.keys where !live.contains(id) { modelQueries.removeValue(forKey: id)?.stop() }
        devices = found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        for i in devices.indices {
            let item = devices[i]
            devices[i].model = known[item.id]?.model ?? item.model
            if !smbOnly && modelQueries[item.id] == nil {
                let query = ModelQuery()
                modelQueries[item.id] = query
                query.start(item) { [weak self] model in
                    guard let self, generation == token,
                        let index = devices.firstIndex(where: { $0.id == item.id }) else { return }
                    devices[index].model = model
                    onDevice?(devices[index])
                }
            }
            devices[i].server = known[item.id]?.server
            guard devices[i].server == nil, resolving[item.id] == nil else { continue }
            resolving[item.id] = Task { [weak self] in
                let address = await Task.detached { resolve(item) }.value
                guard !Task.isCancelled, let self, self.generation == token,
                    let index = self.devices.firstIndex(where: { $0.id == item.id })
                else { return }
                self.resolving[item.id] = nil
                self.devices[index].server = address
                self.onDevice?(self.devices[index])
            }
        }
    }
}

/// Keep a resolved identity only for the lifetime of a mounted service.
/// Credentials are never looked up by the display name.
@MainActor final class BonjourRoutes {
    private var mountedServers = [String: String]()

    func normalize(_ volumes: [Volume]) async -> [Volume] {
        let names = Set(volumes.compactMap(\.service))
        mountedServers = mountedServers.filter { names.contains($0.key) }
        let missing = names.subtracting(mountedServers.keys)
        await withTaskGroup(of: (String, String?).self) { group in
            for name in missing {
                group.addTask {
                    (name, resolve(Device(name: name, domain: "local.", index: 0)))
                }
            }
            for await (name, server) in group {
                if let server { mountedServers[name] = server }
            }
        }
        return volumes.compactMap { $0.resolved(using: mountedServers) }
    }

    func mount(_ target: Target, secret: Secret?) async throws -> [String] {
        let route = try await find(target)
        try Task.checkCancellation()
        if let route { mountedServers[route.name] = route.server }
        return try await Mount().run(target, secret: secret, route: route)
    }

    private func find(_ target: Target) async throws -> BonjourRoute? {
        guard target.host.hasSuffix(".local"), target.port == 445 else { return nil }
        let browser = Discovery()
        browser.start(smbOnly: true)
        defer { browser.stop() }
        // A short, bounded browse also covers shares saved before Bonjour support.
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(100))
            let matches = browser.devices.filter { $0.server == target.server }
            let names = Set(matches.map(\.name))
            guard names.count <= 1 else { return nil }
            if let device = matches.first {
                let route = BonjourRoute(name: device.name, server: target.server)
                guard route.url(for: target) != nil,
                    !browser.devices.contains(where: {
                        $0.name == device.name && $0.server != nil && $0.server != target.server
                    }) else { return nil }
                // NetFS uses the unscoped service name. Check that the system's
                // default interface agrees with the interface used for discovery.
                let name = route.name
                let server = await Task.detached {
                    resolve(Device(name: name, domain: "local.", index: 0))
                }.value
                guard server == target.server else { return nil }
                return route
            }
        }
        return nil
    }
}
