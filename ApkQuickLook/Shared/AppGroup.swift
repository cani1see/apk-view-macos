import Foundation

public enum AppGroup {
    public static let identifier = "group.com.example.ApkQuickLook"

    /// Works in both sandboxed (containerURL) and non-sandboxed (direct path)
    /// processes. The non-sandboxed XPC service needs the direct-path fallback.
    public static var containerURL: URL? {
        if let url = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: identifier) {
            return url
        }
        let home = ProcessInfo.processInfo.environment["HOME"]
            ?? NSHomeDirectory()
        guard !home.isEmpty else { return nil }
        let url = URL(fileURLWithPath: home)
            .appendingPathComponent("Library/Group Containers")
            .appendingPathComponent(identifier, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    public static var cacheDirectory: URL? {
        guard let base = containerURL else { return nil }
        let dir = base.appendingPathComponent("Library/Caches/ApkQuickLook", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
