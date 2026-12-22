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
    var icon: NSImage? {
        guard let model, model.count < 64 else { return nil }
        if let type = UTType(
            tag: model, tagClass: UTTagClass(rawValue: "com.apple.device-model-code"), conformingTo: nil),
            type.isDeclared
        {
            return NSWorkspace.shared.icon(for: type)
        }
        let symbol =
            model.hasPrefix("Macmini")
            ? "macmini"
            : model.hasPrefix("MacBook")
                ? "laptopcomputer" : model.hasPrefix("iMac") ? "desktopcomputer" : "server.rack"
        return NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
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
            if let t = try? Target.parse(raw), t.target.share.isEmpty {
                Unmanaged<Answer>.fromOpaque(opaque).takeUnretainedValue().server = t.target.server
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
    private var models = [String: String]()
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
        models.removeAll()
        searching = false
    }
    func start() {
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
        for type in ["_smb._tcp", "_device-info._tcp"] {
            if #available(macOS 26, *) {
                tasks.append(
                    Task { [weak self] in
                        let browser = NetworkBrowser(
                            for: .bonjour(type, domain: "local.", includeTxtRecord: true))
                        browser.onStateUpdate { [weak self] _, state in
                            guard type == "_smb._tcp", self?.generation == token else { return }
                            switch state {
                            case .ready: self?.recordAccess(nil)
                            case .waiting(let error), .failed(let error): self?.recordAccess(error)
                            default: break
                            }
                        }
                        do {
                            try await browser.run { entries in
                                self?.receive(entries.map(\.result), type, token)
                            }
                        } catch let error as NWError {
                            if type == "_smb._tcp", self?.generation == token { self?.recordAccess(error) }
                        } catch {}
                    })
            } else {
                let b = NWBrowser(for: .bonjourWithTXTRecord(type: type, domain: "local."), using: .tcp)
                b.browseResultsChangedHandler = { [weak self] results, _ in
                    Task { @MainActor in self?.receive(Array(results), type, token) }
                }
                b.stateUpdateHandler = { [weak self] state in
                    Task { @MainActor in
                        guard type == "_smb._tcp", self?.generation == token else { return }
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
    }
    private func receive(_ results: [NWBrowser.Result], _ type: String, _ token: UUID) {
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
        if type == "_device-info._tcp" {
            models.removeAll()
            for item in found { models[item.id] = item.model }
            for i in devices.indices { devices[i].model = models[devices[i].id] }
            return
        }
        if !found.isEmpty { recordAccess(nil) }
        let known = Dictionary(uniqueKeysWithValues: devices.map { ($0.id, $0) })
        let live = Set(found.map(\.id))
        for id in resolving.keys where !live.contains(id) { resolving.removeValue(forKey: id)?.cancel() }
        devices = found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        for i in devices.indices {
            let item = devices[i]
            devices[i].model = models[item.id] ?? item.model
            devices[i].server = known[item.id]?.server
            guard devices[i].server == nil, resolving[item.id] == nil else { continue }
            resolving[item.id] = Task { [weak self] in
                let address = await Task.detached { resolve(item) }.value
                guard !Task.isCancelled, let self, self.generation == token,
                    let index = self.devices.firstIndex(where: { $0.id == item.id })
                else { return }
                self.resolving[item.id] = nil
                self.devices[index].server = address
            }
        }
    }
}
