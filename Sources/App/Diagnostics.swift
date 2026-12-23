#if DEBUG
    import AppKit
    import Foundation
    import Synchronization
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
            var device = Device(name: "Studio", domain: "local.", index: 0)
            guard device.icon == nil else { throw Issue.configuration }
            for code in ["iMac19,1", "Macmini9,1", "Mac14,3", "MacBookAir10,1"] {
                device.model = code
                guard device.icon != nil, device.modelType != nil else { throw Issue.configuration }
            }
            device.model = String(repeating: "x", count: 100)
            guard device.modelType == nil, device.icon == nil else { throw Issue.configuration }
            print("PASS Bonjour system icons and unknown device fallback")
            let icons = DeviceIcons(defaults: defaults)
            let share = Share(target: try Target.parse("studio.local/Photos"), name: "", account: nil)
            device.server = share.target.server
            device.model = "Mac14,3"
            icons.remember(device)
            guard icons.image(for: share.target.server) != nil,
                icons.image(for: "smb://other.local") == nil else { throw Issue.configuration }
            icons.configure([share])
            let reopened = DeviceIcons(defaults: defaults)
            reopened.configure([share])
            guard reopened.code(for: share.target.server) == device.model,
                reopened.name(for: share.target.server) == device.name else { throw Issue.configuration }
            reopened.configure([])
            let removed = DeviceIcons(defaults: defaults)
            removed.configure([share])
            guard removed.image(for: share.target.server) == nil else { throw Issue.configuration }
            print("PASS device icons across selection, restart and removal")
            let discovery = c.discovery
            guard !discovery.denied else { throw Issue.configuration }
            discovery.recordAccess(.posix(.EPERM))
            guard !discovery.denied else { throw Issue.configuration }
            discovery.recordAccess(.dns(Int32(kDNSServiceErr_PolicyDenied)))
            guard discovery.denied else { throw Issue.configuration }
            discovery.recordAccess(nil)
            guard !discovery.denied else { throw Issue.configuration }
            print("PASS Bonjour unknown, unrelated error, policy denial, recovery")
            let host = try Target.parse("smb://nas.test:1445")
            let en = Bundle.main.preferredLocalizations.first == "en"
            let count = 2
            guard String(localized: "\(count) ausgewählt") == (en ? "2 selected" : "2 ausgewählt"),
                Issue.system(42).message == (en ? "System error (42)" : "Systemfehler (42)"),
                Stage.online.label == (en ? "Connected" : "Verbunden")
            else { throw Issue.configuration }
            print("PASS localization", en ? "en" : "de")
            let shares = ShareListing.targets(
                ["Fotos", "fotos", "Musik & Hörbücher", "../a", "IPC$", "a/b", ""], on: host)
            guard shares.count == 2, shares.allSatisfy({ $0.server == host.server }),
                try shares.allSatisfy({ try Target.parse($0.url.absoluteString) == $0 })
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
            let first = Share(target: try Target.parse("test.invalid/Photos"), name: "Fotos", account: nil)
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

            var runs = 0
            let settings = Coordinator(store: store, snapshot: { [] }) { _, _ in
                runs += 1
                throw Issue.offline
            }
            settings.online = true
            try await settings.save([first], credential: nil, replace: nil)
            try await until { settings.next[first.id] != nil }
            settings.setAutomation(first.id, reconnect: false)
            let saved = try store.read()
            guard saved.items.first?.onStart == true, saved.items.first?.reconnect == false,
                settings.next.isEmpty, runs == 1
            else { throw Issue.configuration }
            settings.setAutomation(first.id, reconnect: true)
            try await until { runs == 2 && settings.next[first.id] != nil }
            settings.pause(first)
            settings.setAutomation(first.id, onStart: false)
            settings.setAutomation(first.id, reconnect: false)
            settings.setAutomation(first.id, reconnect: true)
            let paused = try store.read()
            guard paused.paused.contains(first.id), paused.items.first?.onStart == false,
                paused.items.first?.reconnect == true, runs == 2
            else { throw Issue.configuration }
            settings.stop()
            print("PASS per-share switches persist independently, stop and resume retries, respect pause")

            var mountedKeys = [String]()
            let multi = Coordinator(store: store, snapshot: { [] }) { target, _ in
                mountedKeys.append(target.key)
                throw Issue.denied
            }
            multi.online = true
            var source = first
            source.onStart = false
            try await multi.save([source], credential: nil, replace: nil)
            let additional = ShareListing.targets(
                ["Photos", "Music", "Projects", "IPC$"], on: try Target.parse(source.target.server)
            )
            .filter { $0.share != source.target.share }
            .map { Share(target: $0, name: "", account: nil, onStart: false, reconnect: false) }
            try await multi.save(additional, credential: nil, replace: nil, connectNow: true)
            try await until { mountedKeys.count == 2 }
            guard Set(mountedKeys) == Set(additional.map { $0.target.key }),
                multi.lookup(source.id) == source, try store.read().items.count == 3
            else { throw Issue.configuration }
            let removedID = additional[0].id
            let replacement = Share(target: try Target.parse("test.invalid/Research"), name: "", account: nil)
            try await multi.save(
                [replacement], credential: nil, replace: nil, connectNow: true, removing: [removedID])
            try await until { mountedKeys.contains(replacement.target.key) }
            guard multi.lookup(source.id) == source, multi.lookup(removedID) == nil,
                multi.lookup(replacement.id) == replacement, try store.read().items.count == 3
            else { throw Issue.configuration }
            let folder = temp.appending(path: "Team #1", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard Coordinator.matchesRoot(folder, folder), !Coordinator.matchesRoot(temp, folder),
                !Coordinator.matchesRoot(source.target.url, folder) else { throw Issue.configuration }
            let disk = Volume(path: folder.path, target: source.target, user: nil)
            let monitor = Coordinator(store: Store(temp.appending(path: "alerts.json")), snapshot: { [] })
            var sample = source
            sample.reconnect = false
            monitor.config.items = [sample]
            monitor.online = true
            var sent = [UUID]()
            var cleared = [UUID]()
            monitor.alerts = ConnectionAlerts(delay: .milliseconds(25),
                send: { sent.append($0.id) }, clear: { cleared.append($0) })
            func report(_ mounted: Bool) {
                monitor.volumes = mounted ? [disk] : []
                monitor.reconcile(sample, wake: false)
            }
            report(false)
            try await Task.sleep(for: .milliseconds(60))
            report(true)
            report(false)
            report(true)
            try await Task.sleep(for: .milliseconds(60))
            guard sent.isEmpty else { throw Issue.configuration }
            report(false)
            try await until { sent.count == 1 }
            for _ in 0..<50 { report(false) }
            try await Task.sleep(for: .milliseconds(60))
            guard sent == [sample.id] else { throw Issue.configuration }
            report(true)
            guard cleared == [sample.id] else { throw Issue.configuration }
            monitor.online = false
            report(true)
            try await until { sent.count == 2 }
            monitor.online = true
            report(true)
            monitor.pause(sample)
            try await Task.sleep(for: .milliseconds(60))
            guard sent.count == 2, cleared.count == 2 else { throw Issue.configuration }
            monitor.stop()
            print("PASS connection loss, transient outages, deduplication, recovery and manual pause")
            try await verifyRecovery(temp, first)
            let sidebar = Coordinator(store: Store(temp.appending(path: "sidebar.json")), snapshot: { [disk] })
            sidebar.config.items = [source] + additional
            guard sidebar.selection == nil else { throw Issue.configuration }
            sidebar.volumes = [disk]
            guard sidebar.dragURL(source.id) == nil else { throw Issue.configuration }
            sidebar.state[source.id] = .online
            guard sidebar.dragURL(source.id) == disk.url, disk.url.isFileURL else { throw Issue.configuration }
            let dragSource = ShareSidebar.DataSource()
            let table = NSOutlineView()
            table.addTableColumn(NSTableColumn(identifier: .init("Share")))
            table.dataSource = dragSource
            table.delegate = dragSource
            let rows = ([source] + additional + [replacement]).map { s in
                ShareSidebar.Row(id: s.id, name: s.label, server: s.id == replacement.id ? "smb://other.test" : s.target.server,
                    deviceName: "Studio", symbol: "checkmark.circle.fill", connected: true)
            }
            dragSource.select = { sidebar.selection = $0 }
            dragSource.update(table, rows: rows, selection: sidebar.selection)
            guard table.selectedRow == -1 else { throw Issue.configuration }
            table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
            guard sidebar.selection == source.id else { throw Issue.configuration }
            dragSource.clearSelection(in: table)
            guard sidebar.selection == nil, table.selectedRow == -1 else { throw Issue.configuration }
            dragSource.update(table, rows: rows, selection: source.id)
            dragSource.dragURL = sidebar.authorizedDragURL
            let group = dragSource.groups[0]
            guard dragSource.groups.count == 2, group.children.count == 3, table.numberOfRows == 6,
                dragSource.outlineView(table, pasteboardWriterForItem: group) == nil,
                dragSource.outlineView(table, pasteboardWriterForItem: group.children[0]) == nil
            else { throw Issue.configuration }
            table.collapseItem(group)
            guard table.numberOfRows == 3, table.selectedRow == -1 else { throw Issue.configuration }
            var changedRows = rows
            changedRows[1].deviceModel = "Mac14,3"
            dragSource.update(table, rows: changedRows, selection: source.id)
            guard table.numberOfRows == 3, table.selectedRow == -1 else { throw Issue.configuration }
            table.expandItem(dragSource.groups[0])
            guard table.selectedRow == 1 else { throw Issue.configuration }
            table.collapseItem(dragSource.groups[0])
            dragSource.clearSelection(in: table)
            dragSource.update(table, rows: rows, selection: sidebar.selection)
            table.expandItem(dragSource.groups[0])
            guard table.selectedRow == -1, sidebar.selection == nil else { throw Issue.configuration }
            print("PASS empty initial selection, deselection and refresh")
            print("PASS device tree, independent servers, collapse and selection restore")
            let savedGrant = try folder.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                includingResourceValuesForKeys: nil, relativeTo: nil)
            sidebar.saveBookmark(savedGrant, for: source.id)
            await sidebar.restoreAccess()
            // Simulate fresh pasteboards for repeated drags without closing the window.
            func checkRepeatedExports(_ owner: Coordinator) throws {
                dragSource.dragURL = owner.authorizedDragURL
                for _ in 0..<4 {
                    let board = NSPasteboard.withUniqueName()
                    defer { board.releaseGlobally() }
                    guard let writer = dragSource.outlineView(table, pasteboardWriterForItem: dragSource.groups[0].children[0]),
                        board.writeObjects([writer]),
                        let raw = board.string(forType: .fileURL), let received = URL(string: raw),
                        received.isFileURL, received.hasDirectoryPath, received.path == disk.path,
                        received.user == nil, received.password == nil, owner.hasAccess(source.id)
                    else { throw Issue.configuration }
                }
            }
            try checkRepeatedExports(sidebar)
            print("PASS repeated local pasteboard exports including spaces and #")
            sidebar.closeFinderAccess()
            let restoredStore = Store(temp.appending(path: "sidebar.json"))
            let restored = Coordinator(store: restoredStore, snapshot: { [disk] })
            restored.config = try restoredStore.read()
            restored.volumes = [disk]
            restored.state[source.id] = .online
            await restored.restoreAccess()
            guard restored.hasAccess(source.id),
                restored.authorizedDragURL(source.id)?.path == disk.path else { throw Issue.configuration }
            try checkRepeatedExports(restored)
            guard let rawDisk = Volumes.parse("//Studio%20Mac._smb._tcp.local/Photos", path: folder.path),
                let resolved = rawDisk.resolved(using: ["Studio Mac": source.target.server]),
                resolved.target.key == source.target.key else { throw Issue.configuration }
            let bonjour = Coordinator(store: restoredStore, snapshot: { [rawDisk] })
            bonjour.config = restored.config
            bonjour.volumes = [resolved]
            bonjour.state[source.id] = .online
            await bonjour.restoreAccess()
            try checkRepeatedExports(bonjour)
            bonjour.stop()
            print("PASS repeated Finder exports after restore and Bonjour normalization")
            restored.closeFinderAccess()
            guard !restored.hasAccess(source.id) else { throw Issue.configuration }
            restored.remove(source, delete: false)
            guard try restoredStore.read().finderBookmarks?[source.id] == nil else { throw Issue.configuration }
            restored.stop()
            print("PASS read-only Finder bookmark save, reload, access release and deletion")
            sidebar.volumes = [Volume(path: disk.path, target: additional[1].target, user: nil)]
            sidebar.state[additional[1].id] = .online
            guard sidebar.dragURL(additional[1].id) == nil else { throw Issue.configuration }
            sidebar.volumes = []
            sidebar.state = [:]
            print("PASS local drag URL, disconnected and replaced mounts")
            sidebar.selection = additional[1].id
            sidebar.selection = nil
            guard sidebar.selectedShare == nil else { throw Issue.configuration }
            sidebar.selection = additional[1].id
            sidebar.selection = UUID()
            guard sidebar.selectedShare == additional[1] else { throw Issue.configuration }
            sidebar.remove(additional[0], delete: false)
            guard sidebar.selection == additional[1].id else { throw Issue.configuration }
            sidebar.remove(additional[1], delete: false)
            guard sidebar.selection == nil else { throw Issue.configuration }
            sidebar.selection = nil
            guard sidebar.selection == nil else { throw Issue.configuration }
            sidebar.remove(source, delete: false)
            guard sidebar.selectedShare == nil else { throw Issue.configuration }
            sidebar.stop()
            print("PASS no default row, empty clicks, stale IDs, selection after deletion, empty sidebar")
            multi.stop()
            print("PASS independent mounts for two additional shares, original retained")

            var authAttempts = 0
            let auth = Coordinator(store: store, snapshot: { [] }) { _, _ in
                authAttempts += 1
                throw Issue.auth
            }
            let second = Share(target: try Target.parse("test.invalid/Work"), name: "Büro", account: nil)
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
                Share(target: try Target.parse("nas.test/Share\(n)"), name: "", account: nil)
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
        static func verifyRecovery(_ temp: URL, _ item: Share) async throws {
            let disk = Volume(path: "/Volumes/Fixture", target: item.target, user: nil, mountID: 1)
            let disks = Mutex([disk])
            let status = Mutex(Volumes.Health.stale)
            let ejects = Mutex(0)
            let busy = Mutex(true)
            var mounts = 0
            let model = Coordinator(store: Store(temp.appending(path: "health.json")),
                snapshot: { disks.withLock { $0 } }) { _, _ in
                    mounts += 1
                    disks.withLock { $0 = [disk] }
                    return [disk.path]
                }
            defer { model.stop() }
            model.config.items = [item]
            model.online = true
            model.readHealth = { _ in status.withLock { $0 } }
            model.reachable = { _ in true }
            model.ejectStale = { _ in
                ejects.withLock { $0 += 1 }
                if busy.withLock({ $0 }) { throw Issue.busy }
                disks.withLock { $0 = [] }
            }
            model.repairGrace = .zero
            var lost = 0
            var back = 0
            model.alerts = ConnectionAlerts(delay: .milliseconds(5), send: { _ in lost += 1 },
                clear: { _ in }, restored: { _ in back += 1 })
            model.refresh()
            try await until { model.stage(item) == .online }
            model.refresh(resume: true)
            try await until { lost == 1 }
            guard ejects.withLock({ $0 }) == 0 else { throw Issue.configuration }
            model.refresh()
            try await until { ejects.withLock { $0 } == 1 }
            try await Task.sleep(for: .milliseconds(80))
            guard mounts == 0, back == 0, model.stage(item) == .uncertain,
                ejects.withLock({ $0 }) == 1 else { throw Issue.configuration }
            status.withLock { $0 = .responsive }
            model.refresh()
            try await until { back == 1 }
            model.refresh()
            try await Task.sleep(for: .milliseconds(60))
            guard back == 1, lost == 1 else { throw Issue.configuration }
            print("PASS health stale mount, busy protection, cooldown and in-place recovery")

            // A replacement in Finder does not count as an automatic repair.
            var replacement = disk
            replacement.mountID = 2
            disks.withLock { $0 = [replacement] }
            busy.withLock { $0 = false }
            status.withLock { $0 = .stale }
            model.refresh(resume: true)
            try await until { lost == 2 }
            model.refresh()
            try await until { mounts == 1 && back == 2 }
            guard ejects.withLock({ $0 }) == 2 else { throw Issue.configuration }
            status.withLock { $0 = .unavailable }
            model.refresh(resume: true)
            try await until { lost == 3 }
            status.withLock { $0 = .responsive }
            model.connect(item)
            try await until { model.stage(item) == .online }
            guard back == 2, mounts == 1 else { throw Issue.configuration }
            print("PASS recovery remount after clean eject, manual connect stays silent")

            let calls = Mutex(0)
            model.healthTimeout = .milliseconds(15)
            model.readHealth = { _ in
                calls.withLock { $0 += 1 }
                Thread.sleep(forTimeInterval: 0.2)
                return .responsive
            }
            model.refresh(resume: true)
            try await until { lost == 4 }
            for _ in 0..<20 { model.refresh() }
            try await Task.sleep(for: .milliseconds(270))
            guard calls.withLock({ $0 }) == 1, back == 2, model.stage(item) == .uncertain,
                ejects.withLock({ $0 }) == 2 else { throw Issue.configuration }
            disks.withLock { $0 = [replacement] }
            model.refresh()
            try await until { model.stage(item) == .online }
            guard back == 2 else { throw Issue.configuration }
            print("PASS health timeout, no duplicate work, late results ignored, Finder replacement silent")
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
