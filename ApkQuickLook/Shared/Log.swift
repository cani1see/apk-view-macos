import Foundation
import os

public enum Log {
    private static let logger = Logger(subsystem: "com.example.ApkQuickLook", category: "all")

    public static func write(_ msg: String) {
        logger.log("\(msg, privacy: .public)")

        let ts = ISO8601DateFormatter().string(from: Date())
        let line = "[\(ts)] [\(ProcessInfo.processInfo.processName):\(getpid())] \(msg)\n"
        guard let data = line.data(using: .utf8) else { return }

        // Always-writable fallback so a broken App Group doesn't swallow logs.
        append(data, to: URL(fileURLWithPath: "/tmp/apkquicklook.log"))

        if let dir = AppGroup.cacheDirectory {
            append(data, to: dir.appendingPathComponent("debug.log"))
        }
    }

    private static func append(_ data: Data, to file: URL) {
        if !FileManager.default.fileExists(atPath: file.path) {
            try? data.write(to: file)
            return
        }
        if let h = try? FileHandle(forWritingTo: file) {
            defer { try? h.close() }
            try? h.seekToEnd()
            try? h.write(contentsOf: data)
        }
    }
}
