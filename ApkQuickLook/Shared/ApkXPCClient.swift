import Foundation

enum ApkXPCClient {
    /// Calls the embedded XPC service. Returns parsed info on success, throws otherwise.
    static func fetchInfo(for url: URL) async throws -> ApkInfo {
        try await withCheckedThrowingContinuation { cont in
            fetchInfoCompletion(for: url) { result in
                switch result {
                case .success(let info): cont.resume(returning: info)
                case .failure(let err): cont.resume(throwing: err)
                }
            }
        }
    }

    /// Completion-based variant. Use this inside QuickLook callbacks so the
    /// reply handler is guaranteed to fire before the caller returns.
    static func fetchInfoCompletion(for url: URL,
                                    completion: @escaping (Result<ApkInfo, Error>) -> Void) {
        if let cached = ApkCache.load(for: url) {
            completion(.success(cached))
            return
        }

        let conn = NSXPCConnection(serviceName: ApkServiceName.bundleID)
        conn.remoteObjectInterface = NSXPCInterface(with: ApkServiceProtocol.self)
        conn.resume()

        // Make sure completion fires exactly once (error handler + reply could
        // both race in degenerate cases).
        var fired = false
        let fire: (Result<ApkInfo, Error>) -> Void = { result in
            guard !fired else { return }
            fired = true
            completion(result)
            conn.invalidate()
        }

        let proxy = conn.remoteObjectProxyWithErrorHandler { err in
            fire(.failure(err))
        } as? ApkServiceProtocol

        guard let proxy = proxy else {
            fire(.failure(NSError(domain: "ApkXPCClient", code: -1)))
            return
        }

        proxy.parseAPK(atPath: url.path) { data, errMsg in
            if let data = data,
               let info = try? JSONDecoder().decode(ApkInfo.self, from: data) {
                fire(.success(info))
            } else {
                fire(.failure(NSError(domain: "ApkXPCClient", code: -2,
                                      userInfo: [NSLocalizedDescriptionKey: errMsg ?? "parse failed"])))
            }
        }
    }
}
