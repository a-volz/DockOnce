import Foundation

enum Issue: Error, Equatable, LocalizedError {
    case address, duplicate, duplicateUser, account, auth, locked, denied, busy, offline, timeout, cancelled,
        conflict, configuration, folder, permission, unsupported, mountFailed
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
        case .folder: String(localized: "Ordner fehlt oder liegt außerhalb der Freigabe.")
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
        case ENOENT, -5998, -6003: .folder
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
            && path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
                !$0.isEmpty && $0 != "." && $0 != ".."
            }
    }
    static func parse(_ raw: String) throws -> (target: Self, folder: String) {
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
        let parts = path.split(separator: "/", maxSplits: 1).map(String.init)
        return (Self(host: host, port: c.port ?? 445, share: parts.first ?? ""), parts.count > 1 ? parts[1] : "")
    }
}
struct Share: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var target: Target
    var name: String
    var account: UUID?
    var onStart = true
    var reconnect = true
    var folders: [String] = []
    var preferred: String = ""
    var label: String { name.isEmpty ? target.share : name }
    var valid: Bool {
        guard !target.share.isEmpty, Target.validPath(target.share), !target.share.contains("/"),
            let parsed = try? Target.parse(target.server), parsed.target.server == target.server,
            parsed.target.share.isEmpty, folders.allSatisfy(Target.validPath),
            preferred.isEmpty || folders.contains(preferred)
        else { return false }
        return true
    }
}
struct Config: Codable, Equatable, Sendable {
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
    var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
}
struct Secret: Codable, Sendable {
    let server: String
    let user: String
    let password: String
}
