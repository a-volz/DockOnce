#if DEBUG
    import Foundation
    import Network
    import dnssd
    import ServiceManagement

    // Isolated deterministic integration checks. No traffic or real shares.
    @MainActor enum Diagnostics {
        static func verify() async throws {
            let temp = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: temp) }
            let store = Store(temp.appending(path: "settings.json"))
            var attempts = 0
            let c = Coordinator(store: store, snapshot: { [] }) { _, _ in
                attempts += 1
                if attempts == 2 { try await Task.sleep(for: .seconds(10)) }
                throw Issue.offline
            }
            let suite = "DockOnce.LoginTests." + UUID().uuidString
            guard let defaults = UserDefaults(suiteName: suite) else { throw Issue.configuration }
            defer { defaults.removePersistentDomain(forName: suite) }
            for status in [SMAppService.Status.notRegistered, .enabled, .requiresApproval, .notFound] {
                defaults.removePersistentDomain(forName: suite)
                c.login = status
                guard c.needsInitialLoginRegistration(defaults) == (status == .notRegistered)
                else { throw Issue.configuration }
                c.login = .notRegistered
                guard !c.needsInitialLoginRegistration(defaults) else { throw Issue.configuration }
            }
            print("PASS one-time login default, opt-out and approval states")
            let discovery = c.discovery
            guard !discovery.denied else { throw Issue.configuration }
            discovery.recordAccess(.posix(.EPERM))
            guard !discovery.denied else { throw Issue.configuration }
            discovery.recordAccess(.dns(Int32(kDNSServiceErr_PolicyDenied)))
            guard discovery.denied else { throw Issue.configuration }
            discovery.recordAccess(nil)
            guard !discovery.denied else { throw Issue.configuration }
            print("PASS Bonjour unknown, unrelated error, policy denial, recovery")
            let host = try Target.parse("smb://nas.test:1445").target
            let visible = ShareListing.folders([".", "..", ".DS_Store", "a/b", "one", "one", "x\\y", "Büro 2"])
            guard Set(visible) == ["one", "Büro 2"] else { throw Issue.configuration }
            let folderTarget = try Target.parse("nas.test/Example").target
            do {
                _ = try await ShareListing().directories(folderTarget, path: "../outside", secret: nil)
                throw Issue.configuration
            } catch Issue.address {}
            let en = Bundle.main.preferredLocalizations.first == "en"
            let count = 2
            guard String(localized: "\(count) ausgewählt") == (en ? "2 selected" : "2 ausgewählt"),
                Issue.system(42).message == (en ? "System error (42)" : "Systemfehler (42)"),
                Stage.online.label == (en ? "Connected" : "Verbunden")
            else { throw Issue.configuration }
            print("PASS subfolder filtering, path validation and localization", en ? "en" : "de")
            let shares = ShareListing.targets(
                ["Fotos", "fotos", "Musik & Hörbücher", "../a", "IPC$", "a/b", ""], on: host)
            guard shares.count == 2, shares.allSatisfy({ $0.server == host.server }),
                try shares.allSatisfy({ try Target.parse($0.url.absoluteString).target == $0 })
            else { throw Issue.configuration }
            do {
                _ = try await ShareListing().list(
                    host, secret: Secret(server: "smb://other.test", user: "Test", password: "Test"))
                throw Issue.configuration
            } catch Issue.account {}
            do {
                _ = try await Mount().run(host, secret: nil)
                throw Issue.configuration
            } catch Issue.address {}
            print("PASS share names, duplicate filtering, server binding and mount without share rejected")
            let first = Share(target: try Target.parse("test.invalid/Photos").target, name: "Fotos", account: nil)
            c.online = true
            c.config.begin("test")
            try await c.save([first], credential: nil, replace: nil)
            try await until { c.next[first.id] != nil }
            guard attempts == 1 else { throw Issue.configuration }
            c.refresh()
            c.refresh()
            try await Task.sleep(for: .milliseconds(50))
            guard attempts == 1 else { throw Issue.configuration }
            c.refresh(resume: true)
            try await until { attempts == 2 }
            c.pause(first)
            try await Task.sleep(for: .milliseconds(50))
            guard c.next[first.id] == nil, try !store.read().wants(first), c.stage(first) == .idle else {
                throw Issue.configuration
            }
            c.connect(first)
            try await until { attempts == 3 && c.next[first.id] != nil }
            c.suspend(true)
            guard c.next.isEmpty else { throw Issue.configuration }
            c.remove(first, delete: false)
            guard try store.read().items.isEmpty else { throw Issue.configuration }
            c.stop()

            var authAttempts = 0
            let auth = Coordinator(store: store, snapshot: { [] }) { _, _ in
                authAttempts += 1
                throw Issue.auth
            }
            let second = Share(target: try Target.parse("test.invalid/Work").target, name: "Büro", account: nil)
            auth.online = true
            try await auth.save(
                [first, second],
                credential: Secret(server: first.target.server, user: "Test", password: UUID().uuidString),
                replace: nil)
            guard let id = auth.items.first?.account else { throw Issue.account }
            do {
                try await until { auth.config.blocked.contains(id) }
                guard authAttempts == 1, auth.next.isEmpty, auth.items.allSatisfy({ auth.isBlocked($0) }) else {
                    throw Issue.auth
                }
                try await auth.vault.remove(id)
            } catch {
                try? await auth.vault.remove(id)
                throw error
            }
            auth.stop()
            var retries = 0
            let batch = Coordinator(store: store, snapshot: { [] }) { _, _ in
                retries += 1
                throw Issue.offline
            }
            batch.online = true
            let batchShares = try (1...24).map { n in
                Share(target: try Target.parse("nas.test/Share\(n)").target, name: "", account: nil)
            }
            try await batch.save(batchShares, credential: nil, replace: nil)
            try await until { batch.next.count == batchShares.count }
            guard retries == 1, Set(batch.next.values).count == 1 else { throw Issue.configuration }
            for _ in 0..<100 { batch.refresh() }
            try await Task.sleep(for: .seconds(5.8))
            guard retries == 2, batch.next.count == 24, Set(batch.next.values).count == 1 else {
                throw Issue.configuration
            }
            batch.online = false
            batch.refresh()
            try await until { batch.next.isEmpty }
            batch.online = true
            batch.refresh(resume: true)
            try await until { retries == 3 && batch.next.count == 24 }
            batch.stop()
            print("PASS 24 shares, 100 refreshes, one attempt per offline round, network recovery")
            print(
                "PASS retry, event coalescing, cancellation, pause persistence, resume, removal, authentication stop"
            )
        }
        static func until(_ condition: () -> Bool) async throws {
            for _ in 0..<150 {
                if condition() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw Issue.timeout
        }
    }
#endif
