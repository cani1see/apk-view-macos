import Foundation

/// Parser for split APK formats: APKS (SAI), APKM (APKMirror), XAPK (APKPure).
///
/// These are all ZIP containers that bundle a main `base.apk` plus one or more
/// `split_config.*.apk` (or `config.*.apk`) files, along with a JSON manifest
/// describing the package.
public enum SplitApkParser {
    public enum Format {
        case apks   // SAI: meta.sai_v2.json
        case apkm   // APKMirror: info.json
        case xapk   // APKPure: manifest.json
    }

    /// Detect format by file extension. Reliable because each format has
    /// a distinct extension mandated by its tooling.
    public static func detectFormat(at url: URL) -> Format? {
        switch url.pathExtension.lowercased() {
        case "apks": return .apks
        case "apkm": return .apkm
        case "xapk": return .xapk
        default: return nil
        }
    }

    /// Parse a split APK container and return populated `ApkInfo`.
    /// Uses the JSON manifest for metadata, icon.png for the icon, and
    /// the embedded `base.apk` as fallback for anything missing.
    public static func parse(at url: URL) throws -> ApkInfo {
        guard let format = detectFormat(at: url) else {
            throw NSError(domain: "SplitApkParser", code: 1,
                         userInfo: [NSLocalizedDescriptionKey: "Unknown split APK format"])
        }

        var info: ApkInfo
        switch format {
        case .apks: info = parseAPKS(at: url)
        case .apkm: info = parseAPKM(at: url)
        case .xapk: info = parseXAPK(at: url)
        }

        // Report actual file size on disk.
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? NSNumber {
            info.packageSize = size.int64Value
        }

        // Fill gaps (icon / screens / permissions / SDK) by parsing the embedded base.apk.
        if info.iconPNGBase64 == nil || info.minSDK == 0 || info.permissions.isEmpty
            || info.supportScreens.isEmpty {
            fillMissingFromBaseApk(at: url, info: &info)
        }

        // List the split APKs the container ships (e.g. "en", "arm64_v8a", "xxhdpi").
        info.splits = discoverSplitNames(at: url)

        Log.write("split-apk \(format) parsed pkg=\(info.packageName) label=\(info.appName) splits=\(info.splits.count)")
        return info
    }

    // MARK: - Per-format manifest parsers

    private static func parseAPKS(at url: URL) -> ApkInfo {
        var info = ApkInfo()
        if let iconData = ZipReader.readEntry(name: "icon.png", at: url) {
            info.iconPNGBase64 = iconData.base64EncodedString()
        }
        if let metaData = ZipReader.readEntry(name: "meta.sai_v2.json", at: url),
           let json = (try? JSONSerialization.jsonObject(with: metaData)) as? [String: Any] {
            info.packageName = stringValue(json["package"]) ?? ""
            info.appName = stringValue(json["label"]) ?? ""
            info.versionName = stringValue(json["version_name"]) ?? ""
            info.versionCode = intStringValue(json["version_code"]) ?? ""
            info.minSDK = intValue(json["min_sdk"]) ?? 0
            info.targetSDK = intValue(json["target_sdk"]) ?? 0
        }
        return info
    }

    private static func parseAPKM(at url: URL) -> ApkInfo {
        var info = ApkInfo()
        if let iconData = ZipReader.readEntry(name: "icon.png", at: url) {
            info.iconPNGBase64 = iconData.base64EncodedString()
        }
        if let metaData = ZipReader.readEntry(name: "info.json", at: url),
           let json = (try? JSONSerialization.jsonObject(with: metaData)) as? [String: Any] {
            info.packageName = stringValue(json["pname"]) ?? ""
            info.appName = stringValue(json["app_name"]) ?? ""
            info.versionName = stringValue(json["release_version"]) ?? ""
            info.versionCode = intStringValue(json["versioncode"]) ?? ""
            info.minSDK = intValue(json["min_api"]) ?? 0
            if let arches = json["arches"] as? [String] {
                info.supportedABIs = arches
            }
        }
        return info
    }

    private static func parseXAPK(at url: URL) -> ApkInfo {
        var info = ApkInfo()
        if let metaData = ZipReader.readEntry(name: "manifest.json", at: url),
           let json = (try? JSONSerialization.jsonObject(with: metaData)) as? [String: Any] {
            info.packageName = stringValue(json["package_name"]) ?? ""
            info.appName = stringValue(json["name"]) ?? ""
            info.versionName = stringValue(json["version_name"]) ?? ""
            info.versionCode = intStringValue(json["version_code"]) ?? ""
            info.minSDK = intValue(json["min_sdk_version"]) ?? 0
            info.targetSDK = intValue(json["target_sdk_version"]) ?? 0
            if let perms = json["permissions"] as? [String] {
                info.permissions = perms
            }
            if let iconPath = stringValue(json["icon"]),
               let iconData = ZipReader.readEntry(name: iconPath, at: url) {
                info.iconPNGBase64 = iconData.base64EncodedString()
            }
        }
        return info
    }

    // MARK: - base.apk fallback

    /// Extract `base.apk` to a temp file and run the regular ApkParseEngine on it
    /// to backfill any missing icon / SDK / permission data.
    private static func fillMissingFromBaseApk(at url: URL, info: inout ApkInfo) {
        guard let (baseName, baseData) = locateBaseApk(in: url) else {
            Log.write("split-apk: no base APK found in \(url.lastPathComponent)")
            return
        }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("splitapk_base_\(UUID().uuidString).apk")
        do {
            try baseData.write(to: tempURL)
        } catch {
            Log.write("split-apk: failed to write temp base apk: \(error)")
            return
        }
        defer { try? FileManager.default.removeItem(at: tempURL) }

        Log.write("split-apk: parsing inner base apk \(baseName) (\(baseData.count) bytes)")

        // Pull metadata from the base APK for anything still missing.
        let baseInfo: ApkInfo
        do {
            baseInfo = try ApkParseEngine.parse(at: tempURL)
        } catch {
            Log.write("split-apk: base apk parse failed: \(error)")
            return
        }

        if info.packageName.isEmpty { info.packageName = baseInfo.packageName }
        if info.appName.isEmpty { info.appName = baseInfo.appName }
        if info.versionName.isEmpty { info.versionName = baseInfo.versionName }
        if info.versionCode.isEmpty { info.versionCode = baseInfo.versionCode }
        if info.minSDK == 0 { info.minSDK = baseInfo.minSDK }
        if info.targetSDK == 0 { info.targetSDK = baseInfo.targetSDK }
        if info.permissions.isEmpty { info.permissions = baseInfo.permissions }
        if info.supportedABIs.isEmpty { info.supportedABIs = baseInfo.supportedABIs }
        if info.supportScreens.isEmpty { info.supportScreens = baseInfo.supportScreens }
        if info.iconPNGBase64 == nil { info.iconPNGBase64 = baseInfo.iconPNGBase64 }
    }

    /// Find the main APK within the container.
    /// APKS/APKM use `base.apk`. XAPK uses `{package}.apk` or the first
    /// APK that is not a `config.*` / `split_config.*` split.
    private static func locateBaseApk(in url: URL) -> (String, Data)? {
        guard let names = ZipReader.entryNames(at: url) else { return nil }

        // Preferred exact names.
        for candidate in ["base.apk"] {
            if names.contains(candidate),
               let data = ZipReader.readEntry(name: candidate, at: url) {
                return (candidate, data)
            }
        }

        // XAPK-style: any top-level .apk that isn't a config split.
        let apks = names.filter { $0.hasSuffix(".apk") }
        let nonSplit = apks.filter { name in
            let lower = name.lowercased()
            return !lower.hasPrefix("config.")
                && !lower.hasPrefix("split_config.")
                && !lower.contains("/config.")
                && !lower.contains("/split_config.")
        }
        if let main = nonSplit.first,
           let data = ZipReader.readEntry(name: main, at: url) {
            return (main, data)
        }

        // Last resort: first APK we find.
        if let first = apks.first,
           let data = ZipReader.readEntry(name: first, at: url) {
            return (first, data)
        }
        return nil
    }

    /// Return filenames of every APK entry inside the container.
    /// (e.g. `base.apk`, `split_config.x86_64.apk`, `config.en.apk`)
    private static func discoverSplitNames(at url: URL) -> [String] {
        guard let names = ZipReader.entryNames(at: url) else { return [] }
        return names.filter { $0.lowercased().hasSuffix(".apk") }
            .map { ($0 as NSString).lastPathComponent }
            .sorted()
    }

    // MARK: - JSON coercion helpers

    private static func stringValue(_ v: Any?) -> String? {
        if let s = v as? String, !s.isEmpty { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }

    private static func intValue(_ v: Any?) -> Int? {
        if let n = v as? Int { return n }
        if let n = v as? NSNumber { return n.intValue }
        if let s = v as? String { return Int(s) }
        return nil
    }

    private static func intStringValue(_ v: Any?) -> String? {
        if let s = v as? String, !s.isEmpty { return s }
        if let n = v as? Int { return String(n) }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }
}
