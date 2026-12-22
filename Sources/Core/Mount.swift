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
            let source = str(&fs.f_mntfromname)
            let path = str(&fs.f_mntonname)
            guard var components = URLComponents(string: "smb:" + source), components.password == nil else {
                return nil
            }
            let user = components.user
            components.user = nil
            components.host = components.host?.replacingOccurrences(of: "._smb._tcp.local.", with: ".local")
            guard let raw = components.string, let dest = try? Target.parse(raw), !dest.target.share.isEmpty
            else { return nil }
            return Volume(path: path, target: dest.target, user: user)
        }
    }
    static func contained(_ root: URL, folder: String) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            guard folder.isEmpty || Target.validPath(folder) else { throw Issue.folder }
            let base = root.resolvingSymlinksInPath()
            let child = base.appending(path: folder, directoryHint: .isDirectory).resolvingSymlinksInPath()
            guard child.path == base.path || child.path.hasPrefix(base.path + "/"),
                (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            else { throw Issue.folder }
            return child
        }.value
    }
    static func unmount(_ v: Volume) async throws {
        guard snapshot().contains(v) else { throw Issue.conflict }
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
    func run(_ target: Target, secret: Secret?) async throws -> [String] {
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
                    target.url as CFURL, nil, secret?.user as CFString?, secret?.password as CFString?,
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
