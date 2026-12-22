import Foundation
import LocalAuthentication
import Security

struct Store {
    let file: URL
    init(_ url: URL? = nil) {
        file = url ?? URL.applicationSupportDirectory.appending(path: "DockOnce/Settings.json")
    }
    func read() throws -> Config {
        guard FileManager.default.fileExists(atPath: file.path) else { return Config() }
        let data = try Data(contentsOf: file)
        let config = try JSONDecoder().decode(Config.self, from: data)
        try config.validate()
        return config
    }
    func write(_ config: Config) throws {
        try config.validate()
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(config).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

actor Vault {
    private func query(_ id: UUID) -> [CFString: Any] {
        let context = LAContext()
        context.interactionNotAllowed = true
        return [
            kSecClass: kSecClassGenericPassword, kSecAttrService: "com.andreasvolz.DockOnce.SMB",
            kSecAttrAccount: id.uuidString, kSecUseDataProtectionKeychain: true, kSecAttrSynchronizable: false,
            kSecUseAuthenticationContext: context,
        ]
    }
    private func check(_ code: OSStatus) throws {
        if code == errSecItemNotFound { throw Issue.account }
        if code == errSecInteractionNotAllowed || code == errSecNotAvailable { throw Issue.locked }
        if code != errSecSuccess { throw Issue.system(code) }
    }
    func read(_ id: UUID, server: String) throws -> Secret {
        var q = query(id)
        q[kSecReturnData] = true
        var item: CFTypeRef?
        try check(SecItemCopyMatching(q as CFDictionary, &item))
        guard let data = item as? Data, let secret = try? JSONDecoder().decode(Secret.self, from: data),
            secret.server == server
        else { throw Issue.account }
        return secret
    }
    func insert(_ secret: Secret, id: UUID) throws {
        var q = query(id)
        q[kSecValueData] = try JSONEncoder().encode(secret)
        q[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        q[kSecAttrLabel] = "DockOnce · SMB"
        try check(SecItemAdd(q as CFDictionary, nil))
        do { _ = try read(id, server: secret.server) } catch {
            try? remove(id)
            throw error
        }
    }
    func remove(_ id: UUID) throws {
        let result = SecItemDelete(query(id) as CFDictionary)
        if result != errSecItemNotFound { try check(result) }
    }
}
