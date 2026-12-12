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

        let cacheKey = ApkCache.key(forAPKAt: url)
        var info = try parseMetadata(at: url)
        // Split APK parsers (apks/apkm/xapk) fill iconPNGBase64 directly from
        // the container's icon.png, so only run the APK resolver when it's missing.
        if info.iconPNGBase64 == nil {
            info.iconPNGBase64 = resolveIcon(at: url, metadata: info)?.base64EncodedString()
            if info.iconPNGBase64 == nil {
                Log.write("engine.parse icon extract failed preferred=\(info.iconRelativePath)")
            }
        }
        ApkCache.store(info, for: url, expectedKey: cacheKey)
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
            let cacheKey = ApkCache.key(forAPKAt: url)
            do {
                var info = try parseMetadata(at: url)
                onMetadata(info)
                // Skip APK-level icon resolution if the split APK parser
                // already populated an icon from the container's icon.png.
                if info.iconPNGBase64 == nil {
                    info.iconPNGBase64 = resolveIcon(at: url, metadata: info)?.base64EncodedString()
                    if info.iconPNGBase64 == nil {
                        Log.write("engine.parseProgressively icon extract failed preferred=\(info.iconRelativePath)")
                    }
                }
                onIcon(info)
                ApkCache.store(info, for: url, expectedKey: cacheKey)
            } catch {
                onError(error)
            }
        }
    }

    // MARK: - Stages

    private static func parseMetadata(at url: URL) throws -> ApkInfo {
        Log.write("engine.parse start \(url.path)")

        var info = ApkInfo()
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? NSNumber {
            info.packageSize = size.int64Value
        }

        // Check if this is a split APK format (APKS, APKM, XAPK)
        let ext = url.pathExtension.lowercased()
        if ext == "apks" || ext == "apkm" || ext == "xapk" {
            Log.write("engine.parse detected split APK format: \(ext)")
            do {
                return try SplitApkParser.parse(at: url)
            } catch {
                Log.write("engine.parse split APK parsing failed: \(error), falling back to regular APK parsing")
                // Fall through to regular APK parsing
            }
        }

        do {
            let lines = try AaptRunner.dumpBadging(apk: url)
            Log.write("engine.parse aapt ok lines=\(lines.count)")
            let parsed = ApkParser.parse(badging: lines)
            info.appName = parsed.appName
            info.packageName = parsed.packageName
            info.versionName = parsed.versionName
            info.versionCode = parsed.versionCode
            info.minSDK = parsed.minSDK
            info.targetSDK = parsed.targetSDK
            info.supportedABIs = parsed.supportedABIs
            info.supportScreens = parsed.supportScreens
            info.permissions = parsed.permissions
            info.iconRelativePath = parsed.iconRelativePath
            return info
        } catch {
            Log.write("engine.parse aapt badging failed: \(error)")
            // Fallback for malformed binary manifests that JADX can read but
            // aapt2 rejects (`Bad string block ... decoded length ... vs 0`).
            if let m = BinaryManifestParser.parse(apk: url) {
                info.packageName = m.packageName ?? info.packageName
                info.appName = m.label ?? (m.packageName ?? info.appName)
                info.versionName = m.versionName ?? info.versionName
                info.versionCode = m.versionCode ?? info.versionCode
                info.minSDK = m.minSDK ?? info.minSDK
                info.targetSDK = m.targetSDK ?? info.targetSDK
                info.permissions = m.permissions
                // Keep iconRelativePath empty here — the icon resolver will use
                // BinaryManifestParser again and resolve by resource id/name.
                Log.write("engine.parse fallback manifest package=\(info.packageName) label=\(info.appName) version=\(info.versionName) sdk=\(info.minSDK)/\(info.targetSDK) perms=\(info.permissions.count)")
                return info
            }
            throw error
        }
    }

    private static func resolveIcon(at url: URL, metadata info: ApkInfo) -> Data? {
        let lines = (try? AaptRunner.dumpBadging(apk: url)) ?? []
        return IconExtractor.extractIcon(apk: url,
                                         preferred: info.iconRelativePath,
                                         aaptBadging: lines)
    }
}
