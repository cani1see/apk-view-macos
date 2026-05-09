import Foundation

/// Shared APK parse pipeline used by both the host app (in-process) and the
/// XPC service (out-of-process via `ApkServiceImpl`).
public enum ApkParseEngine {
    /// Full parse: metadata + icon. Suitable for cache-warm paths.
    public static func parse(at url: URL) throws -> ApkInfo {
        if let cached = ApkCache.load(for: url) {
            Log.write("engine.parse cache hit \(url.lastPathComponent)")
            return cached
        }

        var info = try parseMetadata(at: url)
        info.iconPNGBase64 = resolveIcon(at: url, metadata: info)?.base64EncodedString()
        if info.iconPNGBase64 == nil {
            Log.write("engine.parse icon extract failed preferred=\(info.iconRelativePath)")
        }
        ApkCache.store(info, for: url)
        return info
    }

    /// Two-stage parse for interactive UIs: emits metadata first (fast),
    /// then the icon. Cache write happens once both are done.
    public static func parseProgressively(
        at url: URL,
        onMetadata: @escaping (ApkInfo) -> Void,
        onIcon: @escaping (ApkInfo) -> Void,
        onError: @escaping (Error) -> Void
    ) {
        if let cached = ApkCache.load(for: url) {
            Log.write("engine.parseProgressively cache hit \(url.lastPathComponent)")
            onMetadata(cached)
            onIcon(cached)
            return
        }

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                var info = try parseMetadata(at: url)
                onMetadata(info)
                info.iconPNGBase64 = resolveIcon(at: url, metadata: info)?.base64EncodedString()
                if info.iconPNGBase64 == nil {
                    Log.write("engine.parseProgressively icon extract failed preferred=\(info.iconRelativePath)")
                }
                onIcon(info)
                ApkCache.store(info, for: url)
            } catch {
                onError(error)
            }
        }
    }

    // MARK: - Stages

    private static func parseMetadata(at url: URL) throws -> ApkInfo {
        Log.write("engine.parse start \(url.path)")
        let lines = try AaptRunner.dumpBadging(apk: url)
        Log.write("engine.parse aapt ok lines=\(lines.count)")

        var info = ApkParser.parse(badging: lines)

        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? NSNumber {
            info.packageSize = size.int64Value
        }
        // Stash badging lines on the side via the "preferred" fallback only —
        // we re-derive badging if needed in resolveIcon.
        return info
    }

    private static func resolveIcon(at url: URL, metadata info: ApkInfo) -> Data? {
        let lines = (try? AaptRunner.dumpBadging(apk: url)) ?? []
        return IconExtractor.extractIcon(apk: url,
                                         preferred: info.iconRelativePath,
                                         aaptBadging: lines)
    }
}
