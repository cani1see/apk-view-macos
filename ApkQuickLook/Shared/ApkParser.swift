import Foundation

/// Parses `aapt2 dump badging` (or legacy `aapt dump badging`) text output.
/// Output lines take the form:  key: attr='value' attr2='value2'
public enum ApkParser {
    public static func parse(badging lines: [String]) -> ApkInfo {
        var info = ApkInfo()

        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("package:") {
                let attrs = parseAttrs(line)
                info.packageName = attrs["name"] ?? info.packageName
                info.versionName = attrs["versionName"] ?? info.versionName
                info.versionCode = attrs["versionCode"] ?? info.versionCode
            } else if line.hasPrefix("application:") || line.hasPrefix("application-label") {
                let attrs = parseAttrs(line)
                if let label = attrs["label"], !label.isEmpty, info.appName.isEmpty {
                    info.appName = label
                }
                if let icon = attrs["icon"], !icon.isEmpty, info.iconRelativePath.isEmpty {
                    info.iconRelativePath = icon
                }
            } else if line.hasPrefix("launchable-activity:") {
                let attrs = parseAttrs(line)
                if info.appName.isEmpty, let label = attrs["label"], !label.isEmpty {
                    info.appName = label
                }
            } else if line.hasPrefix("sdkVersion:") || line.hasPrefix("minSdkVersion:") {
                info.minSDK = Int(firstQuoted(line) ?? "") ?? info.minSDK
            } else if line.hasPrefix("targetSdkVersion:") {
                info.targetSDK = Int(firstQuoted(line) ?? "") ?? info.targetSDK
            } else if line.hasPrefix("uses-permission:") || line.hasPrefix("uses-permission-sdk-23:") {
                if let name = parseAttrs(line)["name"] {
                    info.permissions.append(name)
                }
            } else if line.hasPrefix("native-code:") {
                info.supportedABIs = allQuoted(line)
            } else if line.hasPrefix("supports-screens:") {
                for scr in ["small", "normal", "large", "xlarge"] where line.contains(scr) {
                    info.supportScreens.append(scr)
                }
            } else if line.hasPrefix("application-icon-") {
                if info.iconRelativePath.isEmpty || !info.iconRelativePath.lowercased().hasSuffix(".png"),
                   let icon = firstQuoted(line) {
                    info.iconRelativePath = icon
                }
            }
        }

        var seen = Set<String>()
        info.permissions = info.permissions.filter { seen.insert($0).inserted }
        return info
    }

    private static func parseAttrs(_ line: String) -> [String: String] {
        guard let colon = line.firstIndex(of: ":") else { return [:] }
        let body = line[line.index(after: colon)...]

        var attrs: [String: String] = [:]
        var i = body.startIndex
        while i < body.endIndex {
            while i < body.endIndex, body[i].isWhitespace { i = body.index(after: i) }
            guard i < body.endIndex else { break }
            let keyStart = i
            while i < body.endIndex, body[i] != "=" { i = body.index(after: i) }
            guard i < body.endIndex else { break }
            let key = String(body[keyStart..<i]).trimmingCharacters(in: .whitespaces)
            i = body.index(after: i)
            guard i < body.endIndex, body[i] == "'" else { continue }
            i = body.index(after: i)
            let valStart = i
            while i < body.endIndex, body[i] != "'" { i = body.index(after: i) }
            let value = String(body[valStart..<i])
            if i < body.endIndex { i = body.index(after: i) }
            if !key.isEmpty { attrs[key] = value }
        }
        return attrs
    }

    private static func firstQuoted(_ line: String) -> String? {
        allQuoted(line).first
    }

    private static func allQuoted(_ line: String) -> [String] {
        var out: [String] = []
        var inside = false
        var buf = ""
        for c in line {
            if c == "'" {
                if inside { out.append(buf); buf = "" }
                inside.toggle()
            } else if inside {
                buf.append(c)
            }
        }
        return out
    }
}
