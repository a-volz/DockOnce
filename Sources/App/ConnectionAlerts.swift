import AppKit
import UserNotifications

/// A loss is eligible only after a working connection. Retries cannot rearm it.
@MainActor final class ConnectionAlerts {
    private var connected = Set<UUID>()
    private var pending: [UUID: Task<Void, Never>] = [:]
    private var reported = Set<UUID>()
    private let delay: Duration
    private let send: (Share) -> Void
    private let restored: (Share) -> Void
    private let clear: (UUID) -> Void

    init(delay: Duration = .seconds(8), send: @escaping (Share) -> Void, clear: @escaping (UUID) -> Void,
        restored: @escaping (Share) -> Void = { _ in }) {
        self.restored = restored
        self.delay = delay
        self.send = send
        self.clear = clear
    }

    func available(_ id: UUID, recovered share: Share? = nil) {
        guard connected.insert(id).inserted else { return }
        let notify = reported.contains(id)
        cancel(id)
        if notify, let share { restored(share) }
    }

    func unavailable(_ share: Share) {
        let id = share.id
        guard connected.remove(id) != nil else { return }
        pending[id] = Task { [weak self, delay] in
            do { try await Task.sleep(for: delay, clock: .suspending) } catch { return }
            guard let self, !Task.isCancelled else { return }
            pending[id] = nil
            reported.insert(id)
            send(share)
        }
    }

    func forget(_ id: UUID) {
        connected.remove(id)
        cancel(id)
    }

    private func cancel(_ id: UUID) {
        pending.removeValue(forKey: id)?.cancel()
        if reported.remove(id) != nil { clear(id) }
    }

    func stop() {
        for task in pending.values { task.cancel() }
        pending.removeAll()
        connected.removeAll()
        reported.removeAll()
    }
}

@MainActor final class NotificationService: NSObject, UNUserNotificationCenterDelegate {
    private let center = UNUserNotificationCenter.current()
    private var requested = false

    func install(on model: Coordinator) {
        center.delegate = self
        model.alerts = ConnectionAlerts(send: { [weak self] share in
            let content = UNMutableNotificationContent()
            content.title = String(localized: "Verbindung unterbrochen")
            content.body = String(localized: "Die Freigabe „\(share.label)“ ist nicht erreichbar.")
            let request = UNNotificationRequest(identifier: share.id.uuidString, content: content, trigger: nil)
            self?.center.add(request, withCompletionHandler: nil)
        }, clear: { [weak self] id in
            self?.center.removePendingNotificationRequests(withIdentifiers: [id.uuidString])
            self?.center.removeDeliveredNotifications(withIdentifiers: [id.uuidString])
        }, restored: { [weak self] share in
            let content = UNMutableNotificationContent()
            content.title = String(localized: "Verbindung wiederhergestellt")
            content.body = String(localized: "Die Freigabe „\(share.label)“ wurde automatisch wieder verbunden.")
            let request = UNNotificationRequest(identifier: share.id.uuidString, content: content, trigger: nil)
            self?.center.add(request, withCompletionHandler: nil)
        })
    }

    func requestIfNeeded() {
        guard !requested else { return }
        requested = true
        Task {
            let settings = await center.notificationSettings()
            guard settings.authorizationStatus == .notDetermined else { return }
            _ = try? await center.requestAuthorization(options: [.alert])
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
            let id = UUID(uuidString: response.notification.request.identifier) else { return }
        await MainActor.run {
            let model = Coordinator.shared
            model.window(model.lookup(id))
        }
    }
}
