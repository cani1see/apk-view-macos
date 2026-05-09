import Foundation

enum ApkXPCClient {
    /// Calls the embedded XPC service. Returns parsed info on success, throws otherwise.
    static func fetchInfo(for url: URL) async throws -> ApkInfo {
        if let cached = ApkCache.load(for: url) {
            return cached
        }

        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<ApkInfo, Error>) in
            let conn = NSXPCConnection(serviceName: ApkServiceName.bundleID)
            conn.remoteObjectInterface = NSXPCInterface(with: ApkServiceProtocol.self)
            conn.resume()

            let proxy = conn.remoteObjectProxyWithErrorHandler { err in
                cont.resume(throwing: err)
                conn.invalidate()
            } as? ApkServiceProtocol

            guard let proxy = proxy else {
                cont.resume(throwing: NSError(domain: "ApkXPCClient", code: -1))
                conn.invalidate()
                return
            }

            proxy.parseAPK(atPath: url.path) { data, errMsg in
                defer { conn.invalidate() }
                if let data = data, let info = try? JSONDecoder().decode(ApkInfo.self, from: data) {
                    cont.resume(returning: info)
                } else {
                    cont.resume(throwing: NSError(
                        domain: "ApkXPCClient", code: -2,
                        userInfo: [NSLocalizedDescriptionKey: errMsg ?? "parse failed"]))
                }
            }
        }
    }
}
