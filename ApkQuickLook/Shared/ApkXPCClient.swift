import Foundation

enum ApkXPCClient {
    /// Upper bound for one parse request. A parse runs several aapt2 calls
    /// (each capped by `AaptRunner.timeout`), so this is deliberately generous;
    /// it only exists so a wedged service can't leave Quick Look waiting forever.
    static let requestTimeout: TimeInterval = 60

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

        // Make sure completion fires exactly once: the reply, the error handler
        // and the timeout can race, and they arrive on different queues.
        let lock = NSLock()
        var fired = false
        let fire: (Result<ApkInfo, Error>) -> Void = { result in
            lock.lock()
            let first = !fired
            fired = true
            lock.unlock()
            guard first else { return }
            completion(result)
            conn.invalidate()
        }

        DispatchQueue.global().asyncAfter(deadline: .now() + requestTimeout) {
            fire(.failure(NSError(domain: "ApkXPCClient", code: -3, userInfo: [
                NSLocalizedDescriptionKey: "APK service did not respond within \(Int(requestTimeout))s"])))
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
