import Foundation

// DOShares serializes cancellation and session teardown. Only the worker reads names.
final class ShareListing: @unchecked Sendable {
    private let request = DOShares()
    static func targets(_ names: [String], on server: Target) -> [Target] {
        var seen = Set<String>()
        return names.compactMap { name -> Target? in
            guard Target.validPath(name), !name.contains("/"), !name.hasSuffix("$"),
                !name.contains("\0")
            else { return nil }
            var item = server
            item.share = name
            guard seen.insert(item.key).inserted else { return nil }
            return item
        }.sorted { $0.share.localizedStandardCompare($1.share) == .orderedAscending }
    }

    // Only the system plug-in receives this ephemeral URL. Never return or persist it.
    private func read(_ target: Target, _ secret: Secret?) throws -> [Target] {
        guard target.share.isEmpty, var parts = URLComponents(url: target.url, resolvingAgainstBaseURL: false)
        else { throw Issue.address }
        if let secret {
            guard secret.server == target.server, !secret.user.isEmpty, !secret.password.isEmpty,
                !secret.user.contains("\0"), !secret.password.contains("\0")
            else { throw Issue.account }
            let safe = CharacterSet(
                charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            let user = secret.user.replacingOccurrences(of: "\\", with: ";")
            guard
                let u = user.addingPercentEncoding(
                    withAllowedCharacters: safe.union(CharacterSet(charactersIn: ";"))),
                let p = secret.password.addingPercentEncoding(withAllowedCharacters: safe)
            else { throw Issue.account }
            parts.percentEncodedUser = u
            parts.percentEncodedPassword = p
        }
        guard let url = parts.url else { throw Issue.address }
        let status = request.read(url, guest: secret == nil)
        guard status == 0 else { throw status == ENOENT ? Issue.offline : Issue.from(status) }
        return Self.targets(request.names, on: target)
    }

    func list(_ target: Target, secret: Secret?) async throws -> [Target] {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let timeout = Task.detached { [self] in
                try await Task.sleep(for: .seconds(30))
                request.cancel()
            }
            defer { timeout.cancel() }
            let result = try await Task.detached(priority: .userInitiated) { [self] in
                try autoreleasepool { try read(target, secret) }
            }.value
            try Task.checkCancellation()
            return result
        } onCancel: { [self] in
            Task.detached { self.request.cancel() }
        }
    }
}
