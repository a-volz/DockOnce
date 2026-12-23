import Foundation

enum Issue: Error, Equatable, LocalizedError {
    case address, duplicate, duplicateUser, account, auth, locked, denied, busy, offline, timeout, cancelled,
        conflict, configuration, unavailableShare, permission, unsupported, mountFailed
    case system(Int32)
    var errorDescription: String? { message }
    var message: String {
        switch self {
        case .address:
            String(localized: "Bitte einen Server oder smb://server/Freigabe ohne Zugangsdaten eingeben.")
        case .duplicateUser: String(localized: "Dieses Konto existiert schon. Wähle es unter „Konto“ aus.")
        case .duplicate: String(localized: "Diese Freigabe ist bereits eingerichtet.")
        case .account: String(localized: "Konto fehlt oder passt nicht zum Server. Bitte neu einrichten.")
        case .auth: String(localized: "Anmeldung fehlgeschlagen. Zugangsdaten prüfen.")
        case .locked: String(localized: "Schlüsselbund gesperrt")
        case .denied: String(localized: "Kein Zugriff auf diese Freigabe.")
        case .busy: String(localized: "Noch verbunden – in Verwendung")
        case .mountFailed: String(localized: "macOS konnte die Freigabe nicht einbinden (−6602).")
        case .offline: String(localized: "Server nicht erreichbar")
        case .timeout: String(localized: "Zeitüberschreitung")
        case .cancelled: String(localized: "Abgebrochen")
        case .conflict: String(localized: "Anderweitig verbunden. Bitte im Finder prüfen.")
        case .configuration:
            String(localized: "Konfiguration konnte nicht sicher gelesen oder gespeichert werden.")
        case .unavailableShare: String(localized: "Freigabe nicht verfügbar.")
        case .permission:
            String(localized: "Zugriff verweigert. Lokales Netzwerk in den Systemeinstellungen prüfen.")
        case .unsupported: String(localized: "SMB oder Anmeldung wird nicht unterstützt.")
        case .system(let code): String(localized: "Systemfehler (\(code))")
        }
    }
    static func from(_ status: Int32) -> Self {
        switch status {
        case -128, ECANCELED: .cancelled
        case EAUTH, ENEEDAUTH, -5045, -5046, -5999, -5023, -5019: .auth
        case EACCES: .denied
        case EPERM: .permission
        case EBUSY: .busy
        case EEXIST: .conflict
        case ENOENT, -5998, -6003: .unavailableShare
        case -6004, ENOTSUP, -5997, -5996: .unsupported
        case ETIMEDOUT: .timeout
        case -6602: .mountFailed
        case EHOSTDOWN, EHOSTUNREACH, ENETDOWN, ENETUNREACH, ECONNRESET, ECONNREFUSED, EPIPE, ENOTCONN,
            ENXIO:
            .offline
        default: .system(status)
        }
    }
}

/// Finder identifies a local SMB service by its instance name, not the SRV host.
/// Only use a fresh, matching SRV answer to choose a mount URL.
struct BonjourRoute: Sendable {
    static let suffix = "._smb._tcp.local"
    let name: String
    let server: String

    static func instance(_ host: String) -> String? {
        let value = host.hasSuffix(".") ? String(host.dropLast()) : host
        guard value.lowercased().hasSuffix(suffix) else { return nil }
        let name = String(value.dropLast(suffix.count))
        guard (1...63).contains(name.utf8.count), Target.validPath(name),
            !name.contains(where: { "@:#?%".contains($0) }) else { return nil }
        return name
    }

    func url(for target: Target) -> URL? {
        guard target.server == server, target.host.hasSuffix(".local"), target.port == 445,
            !target.share.isEmpty, Self.instance(name + Self.suffix) == name,
            let label = name.addingPercentEncoding(withAllowedCharacters: CharacterSet(
                charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")),
            var parts = URLComponents(string: "smb://" + label + Self.suffix),
            parts.host == name + Self.suffix, parts.user == nil, parts.port == nil else { return nil }
        parts.path = "/" + target.share
        return parts.url
    }
}

struct Target: Codable, Equatable, Hashable, Sendable {
    let host: String
    let port: Int
    var share: String
    var server: String { "smb://" + host + (port == 445 ? "" : ":\(port)") }
    var key: String { server + "/" + share.precomposedStringWithCanonicalMapping.lowercased() }
    var url: URL {
        var c = URLComponents()
        c.scheme = "smb"
        c.host = host
        c.port = port == 445 ? nil : port
        c.path = share.isEmpty ? "" : "/" + share
        return c.url!
    }
    static func validPath(_ path: String) -> Bool {
        !path.isEmpty && !path.contains("\\")
            && !path.contains(where: { $0.isNewline || $0.isASCII && ($0.asciiValue ?? 32) < 32 })
            && !path.contains("/") && path != "." && path != ".."
    }
    static func parse(_ raw: String) throws -> Self {
        var input = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if input.hasPrefix("\\\\") {
            input = String(input.dropFirst(2)).replacingOccurrences(of: "\\", with: "/")
        }
        guard !input.isEmpty, !input.contains("\\"), !input.contains(where: { $0.isNewline }) else {
            throw Issue.address
        }
        if !input.contains("://") { input = "smb://" + input }
        guard let c = URLComponents(string: input), c.scheme?.lowercased() == "smb", c.user == nil,
            c.password == nil, c.query == nil, c.fragment == nil, var host = c.host?.lowercased(), !host.isEmpty,
            host.utf8.allSatisfy({
                (97...122).contains($0) || (48...57).contains($0) || ".-_:[]".utf8.contains($0)
            }),
            !host.contains(".."), !host.hasPrefix("."), (1...65535).contains(c.port ?? 445),
            !c.percentEncodedPath.lowercased().contains("%2f")
        else { throw Issue.address }
        if host.hasSuffix(".") { host.removeLast() }
        if host.contains(":") {
            var addr = in6_addr()
            guard host.hasPrefix("["), host.hasSuffix("]"),
                inet_pton(AF_INET6, String(host.dropFirst().dropLast()), &addr) == 1
            else { throw Issue.address }
        } else if host.contains("[") || host.contains("]") {
            throw Issue.address
        }
        var path = String(c.path.dropFirst())
        if path.hasSuffix("/") { path.removeLast() }
        guard path.isEmpty || validPath(path) else { throw Issue.address }
        return Self(host: host, port: c.port ?? 445, share: path)
    }
}
struct Share: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var target: Target
    var name: String
    var account: UUID?
    var onStart = true
    var reconnect = true
    var label: String { name.isEmpty ? target.share : name }
    var valid: Bool {
        guard !target.share.isEmpty, Target.validPath(target.share), !target.share.contains("/"),
            let parsed = try? Target.parse(target.server), parsed.server == target.server,
            parsed.share.isEmpty
        else { return false }
        return true
    }
}
struct Config: Codable, Equatable, Sendable {
    var finderBookmarks: [UUID: Data]?
    var version = 1
    var retained: [UUID: String]?
    var items: [Share] = []
    var suspended = false
    var session = ""
    var paused = Set<UUID>()
    var manual = Set<UUID>()
    var blocked = Set<UUID>()
    func validate() throws {
        var bindings = [UUID: String]()
        for item in items {
            guard let id = item.account else { continue }
            if let server = bindings[id], server != item.target.server { throw Issue.configuration }
            bindings[id] = item.target.server
        }
        guard version == 1, items.allSatisfy(\.valid), Set(items.map(\.id)).count == items.count,
            Set(items.map(\.target.key)).count == items.count
        else { throw Issue.configuration }
    }
    mutating func begin(_ current: String) {
        if current != session {
            paused.removeAll()
            manual.removeAll()
            session = current
        }
    }
    func wants(_ s: Share) -> Bool {
        !suspended && !paused.contains(s.id) && (s.onStart || manual.contains(s.id))
            && !(s.account.map(blocked.contains) ?? false)
    }
}
struct Retry {
    static func delay(_ count: Int, for issue: Issue, automatic: Bool) -> Int? {
        guard count >= 0 else { return nil }
        if issue == .locked { return 30 }
        guard automatic else { return nil }
        switch issue {
        case .offline, .timeout, .mountFailed: break
        case .system where count < 2: break
        default: return nil
        }
        return [5, 15, 30, 60, 120, 300][min(count, 5)]
    }
}
struct Volume: Identifiable, Equatable, Sendable {
    var id: String { path }
    let path: String
    let target: Target
    let user: String?
    var service: String? = nil
    var mountID: UInt64? = nil
    func resolved(using servers: [String: String]) -> Volume? {
        guard let service else { return self }
        guard let server = servers[service], var dest = try? Target.parse(server),
            dest.port == target.port, dest.share.isEmpty else { return nil }
        dest.share = target.share
        return Volume(path: path, target: dest, user: user, service: service, mountID: mountID)
    }

    func sameSource(as other: Volume) -> Bool {
        guard service != nil else { return self == other }
        return mountID == other.mountID && service == other.service && path == other.path && user == other.user
            && target.port == other.target.port && target.share == other.target.share
    }

    var finderURL: URL {
        service.flatMap { BonjourRoute(name: $0, server: target.server).url(for: target) } ?? target.url
    }
    var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
}
struct Secret: Codable, Sendable {
    let server: String
    let user: String
    let password: String
}
