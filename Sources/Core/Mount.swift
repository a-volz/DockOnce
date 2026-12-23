import Foundation
import NetFS

enum Volumes {
    // MNT_NOWAIT only consults the kernel mount table, even when a server is asleep.
    static func snapshot() -> [Volume] {
        let count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count >= 0 else { return [] }
        var entries: [statfs] = .init(repeating: .init(), count: Int(count) + 24)
        let bytes = Int32(entries.count * MemoryLayout<statfs>.stride)
        let n = getfsstat(&entries, bytes, MNT_NOWAIT)
        guard n > 0 else { return [] }
        return entries.prefix(Int(n)).compactMap { item in
            var fs = item
            func str<T>(_ field: inout T) -> String {
                withUnsafeBytes(of: &field) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
            }
            guard str(&fs.f_fstypename) == "smbfs", fs.f_owner == getuid() else { return nil }
            var disk = parse(str(&fs.f_mntfromname), path: str(&fs.f_mntonname))
            disk?.mountID = identity(fs.f_fsid)
            return disk
        }
    }

    private static func identity(_ id: fsid_t) -> UInt64 {
        UInt64(UInt32(bitPattern: id.val.0)) << 32 | UInt64(UInt32(bitPattern: id.val.1))
    }

    enum Health: Sendable { case responsive, stale, unavailable, changed }

    // Only on a bounded worker queue. statfs encourages the SMB client to
    // refresh cached volume data. Its result alone can be cached on error.
    static func health(_ disk: Volume) -> Health {
        guard snapshot().contains(where: { disk.sameSource(as: $0) }) else { return .changed }
        var fs = statfs()
        var root = stat()
        guard statfs(disk.path, &fs) == 0 else { return healthError(errno) }
        guard identity(fs.f_fsid) == disk.mountID else { return .changed }
        guard lstat(disk.path, &root) == 0 else { return healthError(errno) }
        return .responsive
    }

    private static func healthError(_ code: Int32) -> Health {
        switch code {
        case ESTALE, ENOTCONN, ENXIO: .stale
        case ENOENT: .changed
        default: .unavailable
        }
    }

    static func parse(_ source: String, path: String) -> Volume? {
        guard var parts = URLComponents(string: "smb:" + source), parts.password == nil,
            let host = parts.host else { return nil }
        let user = parts.user
        parts.user = nil
        let name = BonjourRoute.instance(host)
        // Validate the share with the normal parser, keeping DNS-SD labels out of host input.
        if name != nil { parts.host = "service.invalid" }
        guard let raw = parts.string, let target = try? Target.parse(raw), !target.share.isEmpty
        else { return nil }
        return Volume(path: path, target: target, user: user, service: name)
    }
    static func unmount(_ v: Volume) async throws {
        guard snapshot().contains(where: { v.sameSource(as: $0) }) else { throw Issue.conflict }
        try await FileManager.default.unmountVolume(at: v.url, options: .withoutUI)
    }
}

// One request per instance. NetFS omits the completion block on cancellation.
@MainActor final class Mount {
    private var request: AsyncRequestID?
    private var continuation: CheckedContinuation<[String], Error>?
    private var timer: Task<Void, Never>?
    private func finish(_ result: Result<[String], Error>, cancel: Bool = false) {
        guard let waiter = continuation else { return }
        continuation = nil
        timer?.cancel()
        if cancel, let request { NetFSMountURLCancel(request) }
        request = nil
        waiter.resume(with: result)
    }
    func run(_ target: Target, secret: Secret?, route: BonjourRoute? = nil) async throws -> [String] {
        guard !target.share.isEmpty, secret == nil || secret?.server == target.server else {
            throw Issue.address
        }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { waiter in
                continuation = waiter
                let options = NSMutableDictionary()
                options["UIOption"] = "NoUI"
                options["Guest"] = secret == nil
                let status = NetFSMountURLAsync(
                    (route?.url(for: target) ?? target.url) as CFURL, nil, secret?.user as CFString?, secret?.password as CFString?,
                    options, nil, &request, .main
                ) { [weak self] code, _, array in
                    let paths = (array as? [String]) ?? []
                    MainActor.assumeIsolated {
                        self?.finish(code == 0 ? .success(paths) : .failure(Issue.from(code)))
                    }
                }
                if status != 0 {
                    finish(.failure(Issue.from(status)))
                    return
                }
                timer = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(35))
                    if !Task.isCancelled { self?.finish(.failure(Issue.timeout), cancel: true) }
                }
            }
        } onCancel: {
            Task { @MainActor in self.finish(.failure(Issue.cancelled), cancel: true) }
        }
    }
}
