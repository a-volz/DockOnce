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

    static func folders(_ names: [String]) -> [String] {
        Set(names.filter { Target.validPath($0) && !$0.contains("/") && !$0.hasPrefix(".") })
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private func read(_ target: Target, path: String, secret: Secret?) throws -> [String] {
        guard let parsed = try? Target.parse(target.server), parsed.target.server == target.server,
            target.share.isEmpty || (Target.validPath(target.share) && !target.share.contains("/")),
            path.isEmpty || (!target.share.isEmpty && Target.validPath(path))
        else { throw Issue.address }
        var user: String?
        var domain: String?
        if let secret {
            guard secret.server == target.server, !secret.user.isEmpty, !secret.password.isEmpty,
                !secret.user.contains("\0"), !secret.password.contains("\0")
            else { throw Issue.account }
            let parts = secret.user.split(maxSplits: 1, omittingEmptySubsequences: false) {
                $0 == "\\" || $0 == ";"
            }
            guard parts.allSatisfy({ !$0.isEmpty }) else { throw Issue.account }
            user = parts.last.map(String.init)
            if parts.count == 2 { domain = String(parts[0]) }
        }
        let status = request.read(
            server: String(target.server.dropFirst("smb://".count)),
            share: target.share, path: path, username: user, domain: domain, password: secret?.password)
        if status == ECANCELED {
            throw Issue.timeout
        }
        guard status == 0 else { throw Issue.from(status) }
        return request.names
    }

    func list(_ target: Target, secret: Secret?) async throws -> [Target] {
        guard target.share.isEmpty else { throw Issue.address }
        return Self.targets(try await fetch(target, path: "", secret: secret), on: target)
    }

    func directories(_ target: Target, path: String, secret: Secret?) async throws -> [String] {
        guard !target.share.isEmpty else { throw Issue.address }
        return Self.folders(try await fetch(target, path: path, secret: secret))
    }

    private func fetch(_ target: Target, path: String, secret: Secret?) async throws -> [String] {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let timeout = Task.detached { [self] in
                try await Task.sleep(for: .seconds(30))
                request.cancel()
            }
            defer { timeout.cancel() }
            let result = try await Task.detached(priority: .userInitiated) { [self] in
                try autoreleasepool { try read(target, path: path, secret: secret) }
            }.value
            try Task.checkCancellation()
            return result
        } onCancel: { [self] in
            Task.detached { self.request.cancel() }
        }
    }
}
