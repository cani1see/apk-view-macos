import Foundation

enum PreviewHTML {
    static func render(_ info: ApkInfo) -> String {
        let icon = info.iconPNGBase64.map { "data:image/png;base64,\($0)" }
            ?? defaultIconDataURI

        let permRows: String
        if info.permissions.isEmpty {
            permRows = "<div class=\"empty\">This package does not require any permission</div>"
        } else {
            permRows = info.permissions
                .map { "<div class=\"perm\">\(escape($0))</div>" }
                .joined()
        }

        let abisRow = info.supportedABIs.isEmpty
            ? ""
            : kv("ABIs", info.supportedABIs.joined(separator: ", "))

        let screensRow = info.supportScreens.isEmpty
            ? ""
            : kv("Screens", info.supportScreens.joined(separator: ", "))

        return """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"><style>
        :root { color-scheme: light dark; }
        body { font: 13px -apple-system, system-ui, sans-serif; margin: 0; padding: 16px; }
        .hdr { display: flex; gap: 16px; align-items: center; margin-bottom: 16px; }
        .hdr img { width: 96px; height: 96px; border-radius: 18px; }
        .hdr .name { font-size: 18px; font-weight: 600; -webkit-user-select:text; user-select:text; }
        .hdr .pkg  { color: gray; font-family: ui-monospace, Menlo, monospace; font-size: 11px; margin-top: 2px; -webkit-user-select:text; user-select:text; }
        .grid { display: grid; grid-template-columns: 110px 1fr; gap: 4px 12px; margin-bottom: 16px; }
        .k { color: gray; -webkit-user-select:none; user-select:none; }
        .v { font-family: ui-monospace, Menlo, monospace; word-break: break-all; -webkit-user-select:text; user-select:text; }
        h2 { font-size: 12px; text-transform: uppercase; letter-spacing: 0.08em; color: gray; margin: 16px 0 6px; -webkit-user-select:none; user-select:none; }
        .perm { font-family: ui-monospace, Menlo, monospace; font-size: 12px; padding: 2px 0; -webkit-user-select:text; user-select:text; }
        .empty { color: gray; font-style: italic; }
        </style></head><body>
          <div class="hdr">
            <img src="\(icon)">
            <div>
              <div class="name">\(escape(info.appName.isEmpty ? "(unknown)" : info.appName))</div>
              <div class="pkg">\(escape(info.packageName))</div>
            </div>
          </div>
          <div class="grid">
            \(kv("Version", "\(info.versionName) (\(info.versionCode))"))
            \(kv("Min SDK", "\(info.minSDK)"))
            \(kv("Target SDK", "\(info.targetSDK)"))
            \(kv("Size", info.packageSize.prettySize(2)))
            \(abisRow)
            \(screensRow)
          </div>
          <h2>Permissions</h2>
          \(permRows)
        </body></html>
        """
    }

    private static func kv(_ k: String, _ v: String) -> String {
        "<div class=\"k\">\(escape(k))</div><div class=\"v\">\(escape(v))</div>"
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
         .replacingOccurrences(of: "<", with: "&lt;")
         .replacingOccurrences(of: ">", with: "&gt;")
         .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static let defaultIconDataURI = "data:image/svg+xml;utf8,"
        + "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 96 96'>"
        + "<rect width='96' height='96' rx='18' fill='%23cccccc'/>"
        + "<text x='48' y='58' text-anchor='middle' font-size='42' fill='white' font-family='sans-serif'>?</text>"
        + "</svg>"
}
