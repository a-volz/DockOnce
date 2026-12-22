import Foundation
import Testing

@testable import DockOnceCore

@Suite struct CoreTests {
    @Test func paths() throws {
        let parsed = try Target.parse("smb://NAS.local.:445/Büro Team/")
        #expect(parsed.key == "smb://nas.local/büro team")
        #expect(try Target.parse(parsed.url.absoluteString) == parsed)
        #expect(try Target.parse("nas.local").share == "")
        #expect(try Target.parse(#"\\NAS\Fotos"#).share == "Fotos")
        #expect(try Target.parse("smb://[::1]:4445/a").port == 4445)
    }
    @Test(arguments: [
        "", "smb://user:pw@nas/a", "smb://user@nas/a", "smb://nas/a?x", "ftp://nas/test", "nas/a/..",
        "nas/a/%2e%2e/b", "nas/a%2Fb", "nas/a//b", "smb://nas:99999/a", "smb://nas/a#fragment",
        "smb://nas/%5Cfoo", "smb://nas/Photos/Archive", #"\\NAS\Fotos\Sommer"#,
    ])
    func reject(_ text: String) { #expect(throws: Issue.self) { try Target.parse(text) } }
    @Test func retries() {
        #expect(
            (0...6).compactMap { Retry.delay($0, for: .offline, automatic: true) } == [
                5, 15, 30, 60, 120, 300, 300,
            ])
        for failure in [Issue.auth, .address, .cancelled, .denied, .permission, .unavailableShare, .account] {
            #expect(Retry.delay(0, for: failure, automatic: true) == nil)
        }
        #expect(Retry.delay(0, for: .timeout, automatic: false) == nil)
        #expect(Retry.delay(2, for: .system(-1), automatic: true) == nil)
        #expect(Issue.from(-6602) == .mountFailed)
        #expect(Retry.delay(3, for: .mountFailed, automatic: true) == 60)
        #expect(Issue.from(EAUTH) == .auth)
    }
    @Test func config() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = Store(root.appending(path: "config.json"))
        var c = try store.read()
        let id = UUID()
        var s = Share(target: try Target.parse("NAS/photos"), name: "Fotos", account: id)
        c.items = [s]
        c.begin("A")
        #expect(c.wants(s))
        c.paused.insert(s.id)
        try store.write(c)
        c = try store.read()
        c.begin("A")
        #expect(!c.wants(s))
        c.begin("B")
        #expect(c.wants(s))
        c.blocked.insert(id)
        #expect(!c.wants(s))
        c.blocked.remove(id)
        c.suspended = true
        #expect(!c.wants(s))
        c.suspended = false
        s.onStart = false
        #expect(!c.wants(s))
        c.manual.insert(s.id)
        #expect(c.wants(s))
        c.items.append(s)
        #expect(throws: Issue.self) { try store.write(c) }
        #expect(try store.read().items.count == 1)
    }
    @Test func legacyShortcutsAreIgnored() throws {
        let item = Share(
            target: try Target.parse("nas.test/Photos"), name: "Photos", account: UUID(), onStart: false)
        var old = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? [String: Any])
        old["folders"] = ["Archive"]
        old["preferred"] = "Archive"
        let decoded = try JSONDecoder().decode(Share.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(decoded == item)
        let saved = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(decoded)) as? [String: Any])
        #expect(saved["folders"] == nil && saved["preferred"] == nil)
    }
}
